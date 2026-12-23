import Foundation
import HermesMarkdown
import Testing
@testable import HermesKit

/// A call played event by event, each at its second.
private struct Call {
    static let start = Date(timeIntervalSince1970: 1_792_000_000)
    var transcript = LiveVoiceCallTranscript()

    mutating func hear(_ event: LiveVoiceCallTranscript.Event, at second: TimeInterval, overVoice: Bool = false) {
        transcript.apply(event, at: Self.start.addingTimeInterval(second), overVoice: overVoice)
    }

    /// The person's words in full, then the voice's.
    mutating func exchange(_ user: String, _ voice: String, id: String, at second: TimeInterval) {
        hear(.userFinal(user, itemID: "u-\(id)"), at: second)
        hear(.voiceFinal(voice, itemID: "v-\(id)"), at: second + 1)
    }

    mutating func finish(at second: TimeInterval) {
        transcript.finish(at: Self.start.addingTimeInterval(second))
    }

    func caption(at second: TimeInterval, talking: Bool) -> LiveVoiceCallTranscript.Caption {
        transcript.caption(at: Self.start.addingTimeInterval(second), voiceIsTalking: talking)
    }

    /// The words of the caption line being said, as the caption shows them.
    func live(at second: TimeInterval, talking: Bool) -> String? {
        caption(at: second, talking: talking).liveLine(voiceIsTalking: talking, replyID: nil)?.settled
    }

    /// The caption's lines, the live one last.
    func shown(at second: TimeInterval, talking: Bool) -> [String] {
        let live = caption(at: second, talking: talking).liveLine(voiceIsTalking: talking, replyID: nil)
        return CallCaptions.lines(history: transcript.callLines(from: Self.start), live: live, limit: 6)
            .map { ($0.isUser ? "> " : "") + $0.settled }
    }

    /// "> " marks the person's lines.
    var lines: [String] { transcript.lines.map { ($0.isUser ? "> " : "") + $0.text } }
}

@Suite("A live call's transcript")
struct LiveVoiceCallTranscriptTests {
    // MARK: Every word

    @Test func directExchangesAreKeptInOrder() {
        var call = Call()
        call.exchange("What's the capital of Peru?", "Lima.", id: "1", at: 0)
        call.exchange("And of Chile?", "Santiago.", id: "2", at: 5)
        #expect(call.lines == ["> What's the capital of Peru?", "Lima.", "> And of Chile?", "Santiago."])
    }

    @Test func wordsWrittenDownAfterTheAnswerBeganStayOnTheirUtterance() {
        var call = Call()
        call.hear(.userSpeechStarted(itemID: nil), at: 0)
        call.hear(.userWords("Book a table for", itemID: nil), at: 1)
        call.hear(.voiceWords("Sure, ", itemID: nil), at: 1.4)
        call.hear(.userWords(" four on Friday", itemID: nil), at: 1.6)
        call.hear(.voiceWords("which restaurant?", itemID: nil), at: 1.8)
        #expect(call.lines == ["> Book a table for four on Friday", "Sure, which restaurant?"])
    }

    @Test func wordsWithAnItemIDFindItHoweverLate() {
        var call = Call()
        call.hear(.userWords("Turn the lights", itemID: "u1"), at: 0)
        call.hear(.voiceFinal("Done.", itemID: "v1"), at: 1)
        call.hear(.userWords(" off, please", itemID: "u1"), at: 9)
        #expect(call.lines == ["> Turn the lights off, please", "Done."])
    }

    @Test func anItemKeepsItsPlaceWhenItsWordsComeAfterTheAnswer() {
        var call = Call()
        call.hear(.userSpeechStarted(itemID: "u1"), at: 0)
        call.hear(.voiceWords("It's four.", itemID: "v1"), at: 2)
        call.hear(.userFinal("What time is it?", itemID: "u1"), at: 3)
        #expect(call.lines == ["> What time is it?", "It's four."])
    }

    @Test func aNewSentenceWellAfterTheAnswerIsItsOwnLine() {
        var call = Call()
        call.hear(.userWords("Hello there", itemID: nil), at: 0)
        call.hear(.voiceWords("Hi. What's up?", itemID: nil), at: 1)
        call.hear(.userWords("What's the weather", itemID: nil), at: 8)
        #expect(call.lines == ["> Hello there", "Hi. What's up?", "> What's the weather"])
    }

    @Test func aRepeatedPieceOfAudioIsWrittenOnce() {
        var call = Call()
        let span = LiveVoiceCallTranscript.Span(startMS: 100, endMS: 400)
        call.hear(.userWords("Hello there", itemID: nil, span: span), at: 0)
        call.hear(.userWords("Hello there", itemID: nil, span: span), at: 0.1)
        #expect(call.lines == ["> Hello there"])
    }

    @Test func aGuessIsReplacedAndTheFinalWordsWin() {
        var call = Call()
        call.hear(.userHypothesis("Wreck a nice", itemID: "u1"), at: 0)
        call.hear(.userHypothesis("Recognize speech", itemID: "u1"), at: 1)
        #expect(call.lines == ["> Recognize speech"])
        call.hear(.userFinal("Recognize speech now.", itemID: "u1"), at: 2)
        call.hear(.userHypothesis("Recognize", itemID: "u1"), at: 2.1)
        #expect(call.lines == ["> Recognize speech now."])
    }

    @Test func anEmptyFinalKeepsWhatWasHeard() {
        var call = Call()
        call.hear(.userHypothesis("Never mind", itemID: "u1"), at: 0)
        call.hear(.userFinal("", itemID: "u1"), at: 1)
        #expect(call.lines == ["> Never mind"])
    }

    @Test func noiseIsNoLine() {
        var call = Call()
        call.hear(.userFinal(" . ", itemID: "u1"), at: 0)
        call.hear(.userSpeechStarted(itemID: "u2"), at: 1)
        #expect(call.lines.isEmpty)
    }

    @Test func aNewConnectionsItemsAreNotTheLastOnes() {
        var call = Call()
        call.hear(.connected, at: 0)
        call.hear(.userFinal("First call", itemID: "item_1"), at: 1)
        call.hear(.connected, at: 10)
        call.hear(.userFinal("Second try", itemID: "item_1"), at: 11)
        #expect(call.lines == ["> First call", "> Second try"])
    }

    // MARK: Over the voice

    @Test func aNodOverTheVoiceIsNoTurn() {
        var call = Call()
        call.hear(.voiceWords("The first step is to preheat ", itemID: "v1"), at: 0)
        call.hear(.userFinal("Mhm.", itemID: "u1"), at: 1, overVoice: true)
        call.hear(.userFinal("Got it", itemID: "u2"), at: 1.5, overVoice: true)
        call.hear(.voiceWords("the oven.", itemID: "v1"), at: 2)
        #expect(call.lines == ["The first step is to preheat the oven."])
        #expect(call.caption(at: 2, talking: true).user.isEmpty)
    }

    @Test func aNodDoesNotSplitAReplyWithoutItemIDs() {
        var call = Call()
        call.hear(.voiceWords("Preheat the oven.", itemID: nil), at: 0)
        call.hear(.userSpeechStarted(itemID: nil), at: 0.5, overVoice: true)
        call.hear(.userWords("Okay", itemID: nil), at: 0.6, overVoice: true)
        call.hear(.voiceWords(" Then grease the pan.", itemID: nil), at: 2)
        #expect(call.lines == ["Preheat the oven. Then grease the pan."])
    }

    @Test(arguments: ["Yeah", "Okay."])
    func theSameWordAfterAQuestionOrInAPauseIsAnAnswer(_ word: String) {
        var asked = Call()
        asked.hear(.voiceWords("Shall I book it?", itemID: "v1"), at: 0)
        asked.hear(.userFinal(word, itemID: "u1"), at: 1, overVoice: true)
        #expect(asked.lines == ["Shall I book it?", "> \(word)"])

        var paused = Call()
        paused.hear(.voiceFinal("I can book it.", itemID: "v1"), at: 0)
        paused.hear(.userFinal(word, itemID: "u1"), at: 3)
        #expect(paused.lines == ["I can book it.", "> \(word)"])
    }

    @Test func realWordsOverTheVoiceAreKept() {
        var call = Call()
        call.hear(.voiceWords("The first step is", itemID: "v1"), at: 0)
        call.hear(.userFinal("Wait, which oven?", itemID: "u1"), at: 1, overVoice: true)
        #expect(call.lines == ["The first step is", "> Wait, which oven?"])
    }

    // MARK: Interrupted

    @Test func aReplyCutOffEndsWhereItWasHeard() {
        var call = Call()
        call.hear(.voiceFinal("One two three four five six seven eight", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 4000, itemID: "v1"), at: 0)
        call.hear(.voiceInterrupted(itemID: "v1", heardMS: 2000), at: 2)
        #expect(call.lines == ["One two three four…"])
    }

    @Test func aReplyHeardToTheEndIsWhole() {
        var call = Call()
        call.hear(.voiceFinal("One two three", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 1500, itemID: "v1"), at: 0)
        call.hear(.voiceInterrupted(itemID: "v1", heardMS: 1500), at: 2)
        #expect(call.lines == ["One two three"])
    }

    @Test func withoutThePlayersCountTheTimeSinceItBeganDecides() {
        var call = Call()
        call.hear(.voiceWords("One two three four five six seven eight", itemID: nil), at: 0)
        call.hear(.voiceAudio(milliseconds: 4000, itemID: nil), at: 0)
        call.hear(.voiceInterrupted(itemID: nil, heardMS: nil), at: 2)
        #expect(call.lines == ["One two three four…"])
    }

    @Test func soundThatArrivesAfterTheInterruptionIsNoReply() {
        var call = Call()
        call.hear(.voiceWords("Lima has about ten million people today.", itemID: nil), at: 0)
        call.hear(.voiceAudio(milliseconds: 4000, itemID: nil), at: 0)
        call.hear(.userWords("Wait, I meant Santiago instead", itemID: nil), at: 1.5, overVoice: true)
        call.hear(.voiceAudio(milliseconds: 200, itemID: nil), at: 1.8)
        call.hear(.voiceInterrupted(itemID: nil, heardMS: nil), at: 2)
        call.hear(.voiceTurnEnded, at: 2.1)
        #expect(call.lines == ["Lima has about ten…", "> Wait, I meant Santiago instead"])
        call.hear(.voiceWords("Santiago has seven.", itemID: nil), at: 4)
        call.hear(.voiceAudio(milliseconds: 1000, itemID: nil), at: 4)
        call.finish(at: 6)
        #expect(call.lines.last == "Santiago has seven.")
        #expect(call.lines.count == 3)
    }

    @Test func aReplyStillPlayingIsCutEvenWhenTheNextOnesSoundHasBegun() {
        var call = Call()
        call.hear(.voiceWords("One two three four five six seven eight.", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 4000, itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 200, itemID: "v2"), at: 1)
        call.hear(.voiceInterrupted(itemID: nil, heardMS: nil), at: 2)
        #expect(call.lines == ["One two three four…"])
    }

    @Test func hangingUpOverAReplyWithAWordlessTailCutsTheReply() {
        var call = Call()
        call.hear(.voiceWords("One two three four five six seven eight.", itemID: nil), at: 0)
        call.hear(.voiceAudio(milliseconds: 3800, itemID: nil), at: 0)
        call.hear(.userWords("hang on a second", itemID: nil), at: 1, overVoice: true)
        call.hear(.voiceAudio(milliseconds: 200, itemID: nil), at: 1.5)
        call.finish(at: 2)
        #expect(call.lines == ["One two three four…", "> hang on a second"])
    }

    // MARK: What the chat has

    /// Gemini: small talk, its answer, and a request Hermes gets before it is written down.
    @Test func aRequestTakenBeforeItsWordsLeavesTheSmallTalkBefore() {
        var call = Call()
        call.hear(.userWords("How was your day so far", itemID: nil), at: 0)
        call.hear(.voiceWords("Quiet, thanks for asking.", itemID: nil), at: 1)
        call.hear(.voiceTurnEnded, at: 3)
        call.hear(.delegated(prompt: "Check the status of the main branch"), at: 5)
        #expect(call.lines == ["> How was your day so far", "Quiet, thanks for asking."])
        call.hear(.userWords("can you see ", itemID: nil), at: 5.3)
        call.hear(.userWords("if everything is green", itemID: nil), at: 5.6)
        #expect(call.lines == ["> How was your day so far", "Quiet, thanks for asking."])
        #expect(call.caption(at: 5.7, talking: false).userOutsideChat.isEmpty)
    }

    @Test func aSecondRequestTakenBeforeItsWordsIsNotRepeated() {
        var call = Call()
        call.hear(.userWords("Check the build", itemID: nil), at: 0)
        call.hear(.delegated(prompt: "Check the build"), at: 1)
        call.hear(.voiceWords("It's green.", itemID: nil), at: 3)
        call.hear(.voiceTurnEnded, at: 4)
        call.hear(.delegated(prompt: "Tell me who merged last"), at: 8)
        call.hear(.userWords("Tell me who merged last", itemID: nil), at: 8.5)
        #expect(call.lines == ["It's green."])
    }

    @Test func aRequestAfterABareOnsetLeavesTheSmallTalkBefore() {
        var call = Call()
        call.hear(.userSpeechStarted(itemID: nil), at: 0)
        call.hear(.userWords("How was your day so far", itemID: nil), at: 0.5)
        call.hear(.voiceWords("Quiet, thanks for asking.", itemID: nil), at: 1.5)
        call.hear(.userSpeechStarted(itemID: nil), at: 3)
        call.hear(.delegated(prompt: "Check the build"), at: 5)
        call.hear(.userWords("Check the build", itemID: nil), at: 11)
        #expect(call.lines == ["> How was your day so far", "Quiet, thanks for asking."])
    }

    @Test func aRequestAfterAnAnswerWithNoSignOfItYetLeavesTheAnsweredWords() {
        var call = Call()
        call.hear(.userWords("How was your day so far", itemID: nil), at: 0)
        call.hear(.voiceWords("Quiet, thanks for asking.", itemID: nil), at: 1)
        call.hear(.delegated(prompt: "Check the build"), at: 6)
        call.hear(.userWords("Check the build please", itemID: nil), at: 6.5)
        #expect(call.lines == ["> How was your day so far", "Quiet, thanks for asking."])
    }

    @Test func aRequestInTheVoicesOwnWordsAfterItSaidLetMeCheckIsTheChatsLine() {
        var call = Call()
        call.hear(.userWords("uh can you see if main is green", itemID: nil), at: 0)
        call.hear(.voiceWords("Let me check.", itemID: nil), at: 1)
        call.hear(.delegated(prompt: "Get the status of the latest pipeline"), at: 2)
        #expect(call.lines == ["Let me check."])
    }

    @Test func anAnsweredGreetingIsNotTheRequestThatNamesIt() {
        var call = Call()
        call.hear(.userWords("Hi", itemID: nil), at: 0)
        call.hear(.voiceWords("Hello.", itemID: nil), at: 1)
        call.hear(.delegated(prompt: "Say hi to Ana for me"), at: 6)
        call.hear(.userWords("Say hi to Ana for me", itemID: nil), at: 6.4)
        #expect(call.lines == ["> Hi", "Hello."])
    }

    @Test func aRequestIsTheWordsItRepeatsNotTheSoundAfterThem() {
        var call = Call()
        call.hear(.userFinal("Check the build on main", itemID: "u1"), at: 0)
        call.hear(.userSpeechStarted(itemID: "u2"), at: 1.5)
        call.hear(.delegated(prompt: "Check the build on main"), at: 2)
        call.hear(.userFinal("My coffee is getting cold", itemID: "u2"), at: 3)
        #expect(call.lines == ["> My coffee is getting cold"])
    }

    @Test func otherWordsAfterARequestWithoutItsOwnAreKept() {
        var call = Call()
        call.hear(.userWords("Check the build", itemID: nil), at: 0)
        call.hear(.delegated(prompt: "Check the build"), at: 1)
        // The same words in two requests: the second has none of its own to come.
        call.hear(.delegated(prompt: "List the failed tests"), at: 1.2)
        call.hear(.voiceWords("Looking.", itemID: nil), at: 1.5)
        call.hear(.voiceTurnEnded, at: 2)
        call.hear(.userWords("My coffee is getting cold", itemID: nil), at: 4)
        #expect(call.lines == ["Looking.", "> My coffee is getting cold"])
        // They are still the person's to ask Hermes about.
        call.hear(.delegated(prompt: "My coffee is getting cold"), at: 5)
        #expect(call.lines == ["Looking."])
    }

    @Test func wordsLongAfterARequestAreNotIts() {
        var call = Call()
        call.hear(.delegated(prompt: "Check the build"), at: 0)
        call.hear(.userWords("Is the build done", itemID: nil), at: 9)
        #expect(call.lines == ["> Is the build done"])
    }

    @Test func whatIsSaidAfterHermesHasTheRequestIsNotTheRequest() {
        var call = Call()
        call.hear(.delegated(prompt: "Check the build"), at: 0)
        call.hear(.userSpeechStarted(itemID: "u1"), at: 1)
        call.hear(.userFinal("And is the build slow", itemID: "u1"), at: 2)
        #expect(call.lines == ["> And is the build slow"])
    }

    @Test func aRequestHermesTookIsTheChatsLine() {
        var call = Call()
        call.exchange("Hi", "Hello.", id: "1", at: 0)
        call.hear(.userFinal("Check the build on main", itemID: "u2"), at: 3)
        call.hear(.delegated(prompt: "Check the build on main"), at: 4)
        // Still captioned, but not as a line the chat lacks.
        let caption = call.caption(at: 4.5, talking: false)
        #expect(caption.user == "Check the build on main")
        #expect(caption.userOutsideChat.isEmpty)
        call.hear(.voiceFinal("On it.", itemID: "v2"), at: 5)
        #expect(call.lines == ["> Hi", "Hello.", "On it."])
    }

    @Test func aRequestInTheVoicesOwnWordsIsStillTheChatsLine() {
        var call = Call()
        call.hear(.userWords("uh can you see if main is green or", itemID: nil), at: 0)
        call.hear(.delegated(prompt: "Check the status of the main branch build"), at: 1)
        call.hear(.userWords(" not", itemID: nil), at: 1.3)
        #expect(call.lines.isEmpty)
    }

    @Test func aRequestWrittenDownAfterHermesTookItIsNotRepeated() {
        var call = Call()
        call.hear(.userSpeechStarted(itemID: "u1"), at: 0)
        call.hear(.delegated(prompt: "Check the build"), at: 1)
        call.hear(.userFinal("Check the build", itemID: "u1"), at: 2)
        #expect(call.lines.isEmpty)
    }

    @Test func wordsAddedAfterHermesTookTheRequestAreKept() {
        var call = Call()
        call.hear(.userWords("Check the build", itemID: "u1"), at: 0)
        call.hear(.delegated(prompt: "Check the build"), at: 1)
        call.hear(.userWords(" and then tell me who broke it", itemID: "u1"), at: 2)
        #expect(call.lines == ["> and then tell me who broke it"])
    }

    @Test func aRewrittenGuessDoesNotBringTheRequestBack() {
        var call = Call()
        call.hear(.userHypothesis("check the build", itemID: "u1"), at: 0)
        call.hear(.delegated(prompt: "check the build"), at: 1)
        call.hear(.userFinal("Check the build.", itemID: "u1"), at: 2)
        #expect(call.lines.isEmpty)
        call.hear(.userFinal("Czech the bill", itemID: "u1"), at: 3)
        #expect(call.lines.isEmpty)
    }

    @Test func aRequestAcrossTwoUtterancesCoversBothAndNothingBefore() {
        var call = Call()
        call.hear(.userFinal("I like this song", itemID: "u0"), at: 0)
        call.hear(.userFinal("Check the build on main", itemID: "u1"), at: 2)
        call.hear(.userFinal("and tell me who broke it", itemID: "u2"), at: 4)
        call.hear(.delegated(prompt: "Check the build on main and tell me who broke it"), at: 5)
        #expect(call.lines == ["> I like this song"])
    }

    @Test func readingOutHermessReplyIsNotAnotherLine() {
        var call = Call()
        call.hear(.relayed("The build is green. It finished ten minutes ago with no warnings."), at: 0)
        call.hear(.voiceFinal("The build is green. It finished ten minutes ago, with no warnings.", itemID: "v1"), at: 1)
        call.hear(.voiceFinal("Anything else you'd like to know?", itemID: "v2"), at: 8)
        #expect(call.lines == ["Anything else you'd like to know?"])
        // Its caption has no line of its own: it is the chat's reply.
        var reading = Call()
        reading.hear(.relayed("The build is green."), at: 0)
        reading.hear(.voiceWords("The build is green.", itemID: "v1"), at: 1)
        #expect(reading.caption(at: 1, talking: true).voice == "The build is green.")
        #expect(reading.caption(at: 1, talking: true).voiceLine == nil)
    }

    @Test func theSameWordsLongAfterTheReplyAreTheVoicesOwn() {
        var call = Call()
        call.hear(.relayed("The build is green."), at: 0)
        call.hear(.voiceFinal("The build is green.", itemID: "v1"), at: 600)
        #expect(call.lines == ["The build is green."])
    }

    // MARK: Hanging up

    @Test func hangingUpKeepsWhatWasBeingSaid() {
        var call = Call()
        call.hear(.voiceWords("One two three four five six seven eight", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 4000, itemID: "v1"), at: 0)
        call.hear(.userWords("Actually, forget", itemID: "u1"), at: 1.5, overVoice: true)
        call.finish(at: 2)
        #expect(call.lines == ["One two three four…", "> Actually, forget"])
        #expect(call.transcript.lines.allSatisfy { !$0.isOpen })
        // A second hang-up, as when the transport closes after the session, changes nothing.
        let once = call.transcript
        call.finish(at: 30)
        #expect(call.transcript == once)
    }

    @Test func aCallThatGoesOnElsewhereStartsNewLines() {
        var call = Call()
        call.hear(.userWords("Are you", itemID: nil), at: 0)
        call.finish(at: 1)
        call.hear(.userWords("Are you there?", itemID: nil), at: 1.5)
        #expect(call.lines == ["> Are you", "> Are you there?"])
    }

    // MARK: Captions

    @Test func theCaptionShowsBothSidesAtOnce() {
        var call = Call()
        call.hear(.voiceWords("The first step is to preheat the oven", itemID: "v1"), at: 0)
        call.hear(.userWords("Wait, which oven", itemID: "u1"), at: 1, overVoice: true)
        let both = call.caption(at: 1, talking: true)
        #expect(both.voice == "The first step is to preheat the oven")
        #expect(both.user == "Wait, which oven")
        // The person's words leave once they are old; the voice's stay while it talks.
        #expect(call.transcript.captionIsMoving(at: Call.start.addingTimeInterval(2)))
        let later = call.caption(at: 6, talking: true)
        #expect(later.user.isEmpty)
        #expect(!later.voice.isEmpty)
        #expect(!call.transcript.captionIsMoving(at: Call.start.addingTimeInterval(6)))
    }

    @Test func thePersonsWordsStayWhileHermesWorks() {
        var call = Call()
        call.hear(.userWords("Check the build", itemID: nil), at: 0)
        #expect(call.caption(at: 1, talking: false).user == "Check the build")
        // The turn settling doesn't clear them at once.
        call.hear(.userFinal("Check the build.", itemID: nil), at: 2)
        #expect(call.caption(at: 3, talking: false).user == "Check the build.")
        #expect(call.caption(at: 7, talking: false).isEmpty)
    }

    @Test func theLastReplyIsNotShownAsTheNextOne() {
        var call = Call()
        call.exchange("Hi", "Hello there.", id: "1", at: 0)
        call.hear(.userFinal("What time is it?", itemID: "u2"), at: 10)
        #expect(call.caption(at: 11, talking: true).voice.isEmpty)
    }

    @Test func wordsAheadOfTheVoiceWaitForIt() {
        var call = Call()
        call.hear(.voiceFinal("One two three four five six seven eight", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 8000, itemID: "v1"), at: 0)
        let early = call.caption(at: 1, talking: true).voice
        #expect(!early.isEmpty && "One two three four".hasPrefix(early))
        #expect(call.caption(at: 8, talking: true).voice == "One two three four five six seven eight")
    }

    @Test func aLongCaptionStartsAtAWord() {
        let words = (1...60).map { "word\($0)" }
        let text = words.joined(separator: " ")
        let tail = LiveVoiceCallTranscript.tail(text, limit: 160)
        #expect(tail.count <= 160)
        #expect(text.hasSuffix(tail))
        #expect(words.contains(String(tail.prefix { $0 != " " })))
        #expect(LiveVoiceCallTranscript.tail("Short", limit: 160) == "Short")
        // Written without spaces, any character can start the line.
        #expect(LiveVoiceCallTranscript.tail(String(repeating: "天気", count: 100), limit: 160).count == 160)
    }

    @Test func eachSpeakerGetsAShareOfAShortCaption() {
        var call = Call()
        let long = (1...60).map { "word\($0)" }.joined(separator: " ")
        call.hear(.voiceWords(long, itemID: "v1"), at: 0)
        #expect(call.caption(at: 0, talking: true).short.voice.count > 90)
        call.hear(.userWords(long, itemID: "u1"), at: 0.5, overVoice: true)
        let short = call.caption(at: 0.5, talking: true).short
        #expect(short.voice.count <= 90 && short.user.count <= 90)
        #expect(short.voice.hasPrefix("word") && short.user.hasPrefix("word"))
    }

    // MARK: The last word

    @Test func finishedWordsShowWholeWithoutPunctuation() {
        var call = Call()
        call.hear(.userFinal("Good morning, I just got back from a long walk by the river", itemID: "u1"), at: 0)
        #expect(call.live(at: 0, talking: false) == "Good morning, I just got back from a long walk by the river")
        call.hear(.voiceFinal("That sounds like a lovely start", itemID: "v1"), at: 1)
        #expect(call.live(at: 1, talking: true) == "That sounds like a lovely start")
    }

    @Test func aWordFollowedByASpaceIsWhole() {
        var call = Call()
        call.hear(.userWords("What time is it in Lima ", itemID: "u1"), at: 0)
        #expect(call.live(at: 0, talking: false) == "What time is it in Lima")
        call.hear(.voiceWords("It is four there ", itemID: "v1"), at: 1)
        #expect(call.live(at: 1, talking: true) == "It is four there")
    }

    @Test func halfAWordWaitsForItsRestOrAPause() {
        var call = Call()
        call.hear(.userWords("What time is it in Li", itemID: nil), at: 0)
        #expect(call.live(at: 0.1, talking: false) == "What time is it in")
        call.hear(.userWords("ma", itemID: nil), at: 0.3)
        #expect(call.live(at: 0.4, talking: false) == "What time is it in")
        #expect(call.live(at: 1.1, talking: false) == "What time is it in Lima")
    }

    /// GPT-Live sends no sound here, so only time can bring out its last word.
    @Test func theVoicesLastWordComesOutWhenItPauses() {
        var call = Call()
        call.hear(.voiceWords("It is four in Lima", itemID: nil), at: 0)
        #expect(call.live(at: 0.1, talking: true) == "It is four in")
        #expect(call.transcript.captionIsMoving(at: Call.start.addingTimeInterval(0.1)))
        #expect(call.live(at: 0.8, talking: true) == "It is four in Lima")
        #expect(!call.transcript.captionIsMoving(at: Call.start.addingTimeInterval(0.8)))
    }

    @Test func wordsUpToWhereTheVoiceHasGotToAreWhole() {
        var call = Call()
        call.hear(.voiceFinal("Lima has about ten million people", itemID: "v1"), at: 0)
        call.hear(.voiceAudio(milliseconds: 5000, itemID: "v1"), at: 0)
        #expect(call.live(at: 0, talking: true) == "Lima")
        #expect(call.live(at: 1.5, talking: true) == "Lima has about")
        #expect(call.live(at: 4, talking: true) == "Lima has about ten million people")
    }

    @Test func theLiveLineIsTheOneInTheTranscript() throws {
        var call = Call()
        call.hear(.userWords("What time is it in Lima ", itemID: "u1"), at: 0)
        let heard = try #require(call.caption(at: 0, talking: false).liveLine(voiceIsTalking: false, replyID: "r1"))
        #expect(heard.isUser && heard.isLive)
        #expect(heard.settled == "What time is it in Lima")
        #expect(heard.id == call.transcript.callLines(from: Call.start).first?.id)

        call.hear(.voiceWords("It's four there. ", itemID: "v1"), at: 1)
        let said = try #require(call.caption(at: 1, talking: true).liveLine(voiceIsTalking: true, replyID: "r1"))
        #expect(!said.isUser)
        #expect(said.settled == "It's four there.")
        #expect(said.id == call.transcript.callLines(from: Call.start).last?.id)

        var reading = Call()
        reading.hear(.relayed("The build is green."), at: 0)
        reading.hear(.voiceWords("The build is green. ", itemID: "v1"), at: 1)
        #expect(reading.caption(at: 1, talking: true).liveLine(voiceIsTalking: true, replyID: "r1")?.id == "r1")
        #expect(LiveVoiceCallTranscript.Caption().liveLine(voiceIsTalking: false, replyID: "r1") == nil)
    }

    @Test func aReplyIsLiveOnlyWhileTheVoiceTalks() {
        var call = Call()
        call.hear(.voiceWords("It's four there. ", itemID: "v1"), at: 0)
        let caption = call.caption(at: 0, talking: true)
        #expect(caption.liveLine(voiceIsTalking: true, replyID: nil)?.settled == "It's four there.")
        // The call may ask again before the caption is worked out afresh.
        #expect(caption.liveLine(voiceIsTalking: false, replyID: nil) == nil)
        #expect(call.caption(at: 1, talking: false).isEmpty)
        #expect(call.transcript.callLines(from: Call.start).map(\.text) == ["It's four there."])
    }

    /// The live line is the last one, so an answered line that came back would sit below its reply.
    @Test func anAnsweredLineDoesNotComeBackBelowItsReply() {
        var call = Call()
        call.hear(.userFinal("I just got back from a long walk", itemID: "u1"), at: 0)
        call.hear(.voiceFinal("Sure, I heard you.", itemID: "v1"), at: 1)
        #expect(call.live(at: 1, talking: true) == "Sure, I heard you.")
        for second in [1.5, 2, 3.5] {
            #expect(call.shown(at: second, talking: false) == ["> I just got back from a long walk", "Sure, I heard you."])
            #expect(call.caption(at: second, talking: false).isEmpty)
        }
        // The next line is live again, below them.
        call.hear(.userFinal("It was lovely", itemID: "u2"), at: 4)
        #expect(call.shown(at: 4, talking: false) == ["> I just got back from a long walk", "Sure, I heard you.", "> It was lovely"])
    }

    @Test func wordsWrittenDownAfterTheReplyJoinTheirLineInPlace() {
        var call = Call()
        call.hear(.userWords("Turn the lights ", itemID: "u1"), at: 0)
        call.hear(.voiceFinal("Done.", itemID: "v1"), at: 1)
        call.hear(.userFinal("Turn the lights off", itemID: "u1"), at: 2)
        #expect(call.shown(at: 2, talking: false) == ["> Turn the lights off", "Done."])
        // The one-line caption still brings the late words.
        #expect(call.caption(at: 2, talking: false).short.user == "Turn the lights off")
    }

    @Test func aLineSaidOverTheVoiceIsLiveOnceItStops() {
        var call = Call()
        call.hear(.voiceFinal("First, preheat the oven.", itemID: "v1"), at: 0)
        call.hear(.userFinal("Wait, which oven", itemID: "u1"), at: 1, overVoice: true)
        #expect(call.live(at: 2, talking: false) == "Wait, which oven")
        #expect(call.shown(at: 2, talking: false) == ["First, preheat the oven.", "> Wait, which oven"])
    }

    @Test func aReplyWithoutAWholeWordYetLeavesThePersonsLineLast() {
        var call = Call()
        call.hear(.userFinal("What time is it in Lima", itemID: "u1"), at: 0)
        call.hear(.voiceWords("It", itemID: "v1"), at: 1)
        #expect(call.shown(at: 1.1, talking: true) == ["> What time is it in Lima"])
        call.hear(.voiceWords("'s four there. ", itemID: "v1"), at: 1.3)
        #expect(call.shown(at: 1.3, talking: true) == ["> What time is it in Lima", "It's four there."])
    }

    @Test func aRequestTheChatHasIsNoLiveLine() {
        var call = Call()
        call.hear(.userFinal("Check the build", itemID: "u1"), at: 0)
        call.hear(.delegated(prompt: "Check the build"), at: 1)
        #expect(call.caption(at: 1, talking: false).liveLine(voiceIsTalking: false, replyID: nil) == nil)
    }
}

@Suite("A live call's transcript, from each engine's events")
struct LiveVoiceCallTranscriptEventTests {
    private typealias Event = LiveVoiceCallTranscript.Event

    private func json(_ text: String) throws -> JSONValue {
        try #require(JSONValue.parse(Data(text.utf8)))
    }

    /// The bug behind the lost words: GPT-Live finishes writing an utterance down after it has
    /// begun to answer. The approval tracker drops those words, and must; the transcript can't.
    @Test func gptLiveWordsAfterItsReplyBegan() throws {
        var transcript = LiveVoiceCallTranscript()
        let events = [
            #"{"type":"input_audio_buffer.speech_started","item_id":"i1"}"#,
            #"{"type":"session.input_transcript.delta","delta":"What's the weather","item_id":"i1","start_ms":0,"end_ms":600}"#,
            #"{"type":"session.output_transcript.delta","delta":"Let me look."}"#,
            #"{"type":"session.input_transcript.delta","delta":" in Split today","item_id":"i1","start_ms":600,"end_ms":1300}"#,
        ]
        for (second, text) in events.enumerated() {
            let event = try #require(Event(voiceLive: json(text)))
            transcript.apply(event, at: Call.start.addingTimeInterval(Double(second)))
        }
        #expect(transcript.lines.map(\.text) == ["What's the weather in Split today", "Let me look."])
    }

    @Test func grokSendsItsGuessesAsItListens() throws {
        let event = RealtimeSocketWire.decode(try json(
            #"{"type":"conversation.item.input_audio_transcription.updated","item_id":"i1","transcript":"What's the"}"#
        ))
        #expect(event == .inputTranscriptUpdated(itemID: "i1", transcript: "What's the"))
        #expect(Event(socket: event, outputSampleRate: 24_000) == .userHypothesis("What's the", itemID: "i1"))
    }

    @Test func socketEnginesMapEveryWord() {
        let map = { Event(socket: $0, outputSampleRate: 24_000) }
        #expect(map(.inputTranscriptDelta(itemID: "i", delta: "a")) == .userWords("a", itemID: "i"))
        #expect(map(.inputTranscriptCompleted(itemID: "i", transcript: "a")) == .userFinal("a", itemID: "i"))
        #expect(map(.outputTranscriptDelta(itemID: "o", delta: "b")) == .voiceWords("b", itemID: "o"))
        #expect(map(.outputTranscriptDone(itemID: "o", transcript: "b")) == .voiceFinal("b", itemID: "o"))
        // A second of 24 kHz, 16-bit sound.
        let second = map(.outputAudioDelta(itemID: "o", pcm16: Data(count: 48_000)))
        #expect(second == .voiceAudio(milliseconds: 1000, itemID: "o"))
        #expect(second?.isAudio == true)
    }

    @Test func geminiMapsEveryWord() {
        #expect(Event(gemini: .setupComplete) == .connected)
        #expect(Event(gemini: .inputTranscription(text: "a")) == .userWords("a", itemID: nil))
        #expect(Event(gemini: .outputTranscription(text: "b")) == .voiceWords("b", itemID: nil))
        #expect(Event(gemini: .interrupted) == .voiceInterrupted(itemID: nil, heardMS: nil))
        #expect(Event(gemini: .turnComplete) == .voiceTurnEnded)
    }
}

@Suite("Spoken lines among the chat's")
struct SpokenCallLinesTests {
    private func line(_ id: String, at offset: TimeInterval?, isUser: Bool = false) -> CallLine {
        CallLine(id: id, isUser: isUser, text: id, offset: offset)
    }

    @Test func theyGoWhereTheyWereSaid() {
        let chat = [line("c1", at: 10), line("c2", at: nil), line("c3", at: 30)]
        let spoken = [line("s1", at: 2), line("s2", at: 20), line("s3", at: 40)]
        #expect(CallTranscript.merged(chat: chat, spoken: spoken).map(\.id) == ["s1", "c1", "c2", "s2", "c3", "s3"])
        #expect(CallTranscript.merged(chat: chat, spoken: []).map(\.id) == ["c1", "c2", "c3"])
        #expect(CallTranscript.merged(chat: [], spoken: spoken).map(\.id) == ["s1", "s2", "s3"])
    }

    @Test func onlyTheLineBeingSaidLeavesTheHistory() {
        let history = [line("spoken-1", at: 1), line("spoken-2", at: 5)]
        let live = CaptionLine(id: "spoken-2", isUser: false, settled: "spoken-1", isLive: true)
        // The first line reads the same as the live one, but it is another line.
        #expect(CallCaptions.earlier(history, live: live).map(\.id) == ["spoken-1"])
    }

    // MARK: Words said while a turn works

    private let start = Date(timeIntervalSince1970: 1_000)

    /// A turn that ran one step from second `second` for `seconds`, then said `answer`.
    private func turn(_ answer: String, step seconds: TimeInterval?, at second: TimeInterval = 27,
                      status: ToolActivity.Status = .succeeded) -> AssistantTurn {
        let tool = ToolActivity(id: "t1", name: "clarify", status: status, startedAt: start.addingTimeInterval(second), duration: seconds)
        return AssistantTurn(id: "a1", steps: [.tool(tool)], answer: answer, startedAt: start.addingTimeInterval(26))
    }

    private func call(_ turn: AssistantTurn) -> [CallLine] {
        let rows: [TranscriptItem] = [
            .user(UserEntry(id: "u1", text: "Set it up", timestamp: start.addingTimeInterval(25))), .assistant(turn),
        ]
        let chat = CallTranscript.lines(of: rows, since: start, callStart: start) { $0.answer }
        let spoken = [line("q1", at: 27), line("y1", at: 38, isUser: true), line("q2", at: 38), line("y2", at: 53, isUser: true),
                      line("later", at: 60)]
        return CallTranscript.merged(chat: chat, spoken: spoken)
    }

    @Test func aReplyComesAfterTheQuestionsItsTurnAsked() throws {
        let lines = call(turn("All set.", step: 27))
        #expect(lines.map(\.turnID) == ["u1", "a1", "q1", "y1", "q2", "y2", "a1", "later"])
        #expect(Set(lines.map(\.id)).count == lines.count)
        // The steps stay where the work began and still open the turn; the words are timed apart.
        #expect(lines[1].id == "a1")
        #expect(lines[1].text.isEmpty)
        #expect(lines[1].work != nil)
        #expect(lines[1].offset == 26)
        #expect(lines[6].text == "All set.")
        #expect(lines[6].work == nil)
        #expect(lines[6].offset == 54)
    }

    @Test func aTurnNothingWasSaidDuringStaysOneLine() {
        // Its step was over at 26.5 s, before the first question at 27.
        #expect(call(turn("All set.", step: 0.5, at: 26)).map(\.id) == ["u1", "a1", "q1", "y1", "q2", "y2", "later"])
        // Still working, or no time known: there is nothing to go by.
        #expect(call(turn("Let me", step: nil, status: .running)).map(\.id) == ["u1", "a1", "q1", "y1", "q2", "y2", "later"])
        #expect(call(turn("", step: 27)).map(\.id) == ["u1", "a1", "q1", "y1", "q2", "y2", "later"])
    }

    @Test func aQuestionAskedAsTheStepsEndComesBeforeTheWords() {
        #expect(call(turn("All set.", step: 0)).map(\.turnID) == ["u1", "a1", "q1", "a1", "y1", "q2", "y2", "later"])
    }

    @Test func aReplyApartFromItsStepsShowsOnceWhileItIsSaid() {
        let lines = call(turn("All set.", step: 27))
        let live = CaptionLine(id: "a1", isUser: false, settled: "All set.", isLive: true)
        let earlier = CallCaptions.earlier(lines, live: live)
        #expect(earlier.map(\.id) == ["u1", "a1", "q1", "y1", "q2", "y2", "later"])
        #expect(earlier[1].text.isEmpty)
        // Once said, the caption keeps its id, so it settles in place.
        #expect(CallCaptions.lines(history: lines, live: nil, limit: 2).map(\.id) == ["a1", "later"])
    }

    // MARK: What the call asks out loud

    private func sentence(_ text: String, at place: Int? = nil) -> SpokenSentence {
        SpokenSentence(text: text, block: 0, range: place.map { $0..<($0 + text.count) } ?? 0..<0)
    }

    private func asked(_ id: String, _ text: String) -> CallLine { CallLine(id: id, isUser: false, text: text, offset: 27) }

    @Test func aQuestionBeingAskedShowsOnce() throws {
        let work = CallWork(title: "Asked a question", symbol: "questionmark", steps: 1, duration: 0, isRunning: true)
        let question = asked("spoken-2", "Ship it? No, or Yes?")
        let history = [CallLine(id: "a1", isUser: false, text: "", offset: 26, work: work), asked("spoken-1", "Which one?"),
                       line("y1", at: 38, isUser: true), question]
        let live = try #require(CallCaptions.hermesVoiceLine(said: [sentence(question.text)], next: nil, turnID: "a1", spoken: history))
        #expect(live.id == "spoken-2")
        let lines = CallCaptions.lines(history: history, live: live, limit: 6)
        #expect(lines.map(\.text) == ["Which one?", "y1", "Ship it? No, or Yes?"])
        #expect(CallCaptions.earlier(history, live: live).map(\.id) == ["a1", "spoken-1", "y1"])
    }

    @Test func aQuestionNeverMixesWithTheReplysWords() throws {
        let question = asked("spoken-1", "Which one?")
        let before = try #require(CallCaptions.hermesVoiceLine(
            said: [sentence("Let me check.", at: 0)], next: sentence("Which one?"), turnID: "a1", spoken: [question]))
        #expect(before.id == "a1")
        #expect(before.text == "Let me check.")
        let after = try #require(CallCaptions.hermesVoiceLine(
            said: [sentence("Let me check.", at: 0), sentence("Which one?"), sentence("All set.", at: 14)],
            next: sentence("Anything else?", at: 23), turnID: "a1", spoken: [question]))
        #expect(after.id == "a1")
        #expect(after.settled == "Let me check. All set.")
        #expect(after.unsettled == " Anything else?")
    }

    @Test func aReplysOwnQuestionStaysTheReplys() {
        // The reply repeats, word for word, what the call asked before.
        let live = CallCaptions.hermesVoiceLine(said: [sentence("Which one?", at: 0)], next: nil, turnID: "a1",
                                                spoken: [asked("spoken-1", "Which one?")])
        #expect(live?.id == "a1")
        #expect(CallCaptions.hermesVoiceLine(said: [], next: nil, turnID: "a1", spoken: []) == nil)
    }
}
