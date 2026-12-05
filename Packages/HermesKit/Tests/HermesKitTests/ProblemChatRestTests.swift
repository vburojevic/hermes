import Foundation
import Testing
@testable import HermesKit

/// The rest of a chat's rows (`docs/errors.md` §8.4–§8.6): a failure names its real cause in
/// short, Hermes's refusals keep Hermes's words and are never red, and no row is empty.
@Suite("Problem: chat rest")
struct ProblemChatRestTests {
    private static let gateway = Problem.Context(host: "studio-mac", port: 8642, name: "Studio Mac", device: .iphone)

    /// A cause as the shared rows build it: a headline and its cause in short.
    private static let timedOut = Problem(
        "net.timedOut", .chat, "§8.1",
        headline: "Studio Mac didn't answer", cause: "Studio Mac didn't answer in time.", detail: Problem.Detail(domain: "NSURLErrorDomain", code: -1001))

    private static let refusal = Problem(
        "approve.refused", .chat, "§8.4", tone: .refusal, headline: "This request already has an answer")

    // MARK: Approvals and questions (§8.4)

    @Test func anAnswerThatDidntLandSaysWhyAndOffersTryAgain() {
        let problem = Problem.answerFailed(Self.timedOut)
        #expect(problem.id == "approve.apiFailed")
        #expect(problem.tone == .error)
        #expect(problem.headline == "Hermes didn't get your answer")
        #expect(problem.cause == "Studio Mac didn't answer in time.")
        #expect(problem.actions == [.tryAgain])
        #expect(problem.detail?.text == "NSURLErrorDomain -1001")
    }

    /// Bot Mode's socket dropping under an answer (a system socket error, not a URLError) reads as
    /// the socket reconnecting, never as an error the app can't explain.
    @Test func anAnswerCutOffByASocketDropNamesTheDrop() {
        let posix = NSError(domain: NSPOSIXErrorDomain, code: 57)
        let dropped = GatewaySocket.dropped(posix, host: "studio-mac")
        #expect((dropped as? GatewaySocket.Failure)?.closeKind == .lost)
        let problem = Problem.answerFailed(Problem.of(dropped, in: Self.gateway))
        #expect(problem.id == "approve.apiFailed")
        #expect(problem.cause == "Reconnecting…")
        #expect(problem.detail?.text == "GatewaySocket 4")

        let network = URLError(.networkConnectionLost)
        #expect((GatewaySocket.dropped(network, host: "studio-mac") as? URLError)?.code == .networkConnectionLost)
    }

    @Test func anAnswerHermesRefusedKeepsHermessWords() {
        let problem = Problem.answerFailed(Self.refusal)
        #expect(problem.id == "approve.refused")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "This request already has an answer")
        #expect(problem.actions.isEmpty)
    }

    @Test func aRefusalThatAsksForAnotherTryOffersTryAgainOnce() {
        let problem = Problem.answerRefused("The approval timed out. Try again.")
        #expect(problem.headline == "The approval timed out")
        #expect(problem.message == "The approval timed out.")
        #expect(problem.actions == [.tryAgain])
    }

    @Test func aRefusalShowsItsHiddenCharacters() {
        let problem = Problem.answerRefused("Denied \u{202E}txt.exe")
        #expect(problem.headline.contains("⟨U+202E⟩"))
    }

    @Test func aQueuedAnswerNamesTheGateway() {
        let problem = Problem.answerQueued(gateway: "Studio Mac")
        #expect(problem.tone == .warning)
        #expect(problem.message == "Your answer goes to Studio Mac when it's back.")
        #expect(problem.receiptLine == "Your answer goes to Studio Mac when it's back.")
    }

    @Test func aQueuedAnswerThatWaitsSaysWhyInTheAwayRowsWords() {
        let problem = Problem.answerQueued(gateway: "Studio Mac", cause: Self.timedOut)
        #expect(problem.tone == .warning)
        #expect(problem.cause == "Studio Mac didn't answer in time.")
        #expect(problem.receiptLine == "Your answer goes to Studio Mac when it's back. Studio Mac didn't answer in time.")
        #expect(problem.detail?.text == "NSURLErrorDomain -1001")
    }

    @Test func hiddenMarksShowOnlyForACommandThatHasThem() {
        #expect(Problem.hiddenMarks(in: "ls -la") == nil)
        let problem = Problem.hiddenMarks(in: "rm \u{202E}fdp.txt")
        #expect(problem?.id == "approve.hiddenMarks")
        #expect(problem?.tone == .warning)
    }

    @Test func allowAllSaysWhichWayItDidntGo() {
        #expect(Problem.allowAllFailed(on: true, cause: Self.timedOut).headline == "Allow-all didn't turn on")
        #expect(Problem.allowAllFailed(on: false, cause: Self.timedOut).headline == "Allow-all didn't turn off")
    }

    // MARK: Follow-ups, helpers and background processes (§8.5)

    @Test func aHelperThatWouldntStopSaysWhyOrThatItHadFinished() {
        let failed = Problem.helperStopFailed(number: "2", cause: Self.timedOut)
        #expect(failed.headline == "Couldn't stop helper 2")
        #expect(failed.cause == "Studio Mac didn't answer in time.")
        #expect(Problem.helperStopFailed(number: "2", cause: nil).cause == "It had already finished.")
    }

    @Test func aNoteThatDidntReachAHelperIsANetworkFailureNotFinished() {
        let problem = Problem.helperNoteFailed(number: "3", cause: Self.timedOut)
        #expect(problem.headline == "Your note didn't reach helper 3")
        #expect(problem.cause == "Studio Mac didn't answer in time.")
        #expect(problem.actions == [.tryAgain])
    }

    @Test func aSteerWithNoAnswerSaysSoWithoutSendingAgain() {
        let problem = Problem.steerUnknown(gateway: "Studio Mac")
        #expect(problem.headline == "No word from Studio Mac on this note")
        #expect(problem.actions.isEmpty)
    }

    @Test func aMessageTheGatewayDidntHoldStaysOnTheDeviceAndSaysWhy() {
        let note = UpNextNote.keptOnDevice(cause: "Studio Mac didn't answer in time.")
        #expect(note.line(gateway: "Studio Mac")
            == "Kept on this device: Studio Mac didn't take it. Studio Mac didn't answer in time.")
        #expect(note.storedKey == nil)
        #expect(Problem.holdKept(gateway: "Studio Mac", cause: "x").tone == .warning)
    }

    @Test func aProcessStopThatDidntGoOffersStopAgain() {
        let problem = Problem.processStopFailed(cause: Self.timedOut)
        #expect(problem.headline == "Didn't stop")
        #expect(problem.actions == [.stopAgain])
    }

    @Test func aGoalTheGatewayKeptSaysSo() {
        let problem = Problem.goalNotCleared(gateway: "Studio Mac", cause: Self.timedOut)
        #expect(problem.id == "follow.goalClear")
        #expect(problem.tone == .warning)
        #expect(problem.headline == "Studio Mac still has this goal")
        #expect(Problem.goalNotCleared(gateway: "Studio Mac", cause: Self.refusal).tone == .refusal)
    }

    // MARK: Models, commands and search (§8.6)

    @Test func aCommandHermesRefusedIsHermessWordsAndNeverEmpty() {
        let error = GatewayRPCError(code: 4004, message: "Unknown skill: deploy\nmore", data: nil)
        let problem = Problem.command(name: "deploy", error: error, in: Self.gateway)
        #expect(problem.id == "cmd.failed")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "/deploy didn't run")
        #expect(problem.cause == "Unknown skill: deploy.")
    }

    @Test func aCommandThatFailedWithoutWordsStillSaysWhy() {
        let error = GatewayRPCError(code: 4004, message: "", data: nil)
        let problem = Problem.command(name: "compress", error: error, in: Self.gateway)
        #expect(problem.headline == "/compress didn't run")
        #expect(!(problem.cause ?? "").isEmpty)
        let timedOut = Problem.commandFailed(name: "compress", cause: Self.timedOut)
        #expect(timedOut.cause == "Studio Mac didn't answer in time.")
    }

    @Test func aReasoningValueThatIsntALevelListsTheLevels() {
        let problem = Problem.reasoningInvalid(value: "max", levels: ["off", "low", "high"])
        #expect(problem.headline == "“max” isn't a reasoning level")
        #expect(problem.fix == ["Use off, low, or high."])
    }

    @Test func aSwitchTheGatewayDidntTakeKeepsWhatTheChatHad() {
        let problem = Problem.runSettingNotApplied("Claude Opus", cause: Self.timedOut)
        #expect(problem.id == "model.switchSilent")
        #expect(problem.tone == .warning)
        #expect(problem.headline == "Couldn't switch to Claude Opus, so the chat keeps what it had")
        #expect(problem.cause == "Studio Mac didn't answer in time.")
        #expect(Problem.runSettingNotApplied("high reasoning", cause: Self.refusal).tone == .refusal)
    }

    @Test func renamingAnUnsavedChatAsksForAMessageFirst() {
        #expect(Problem.titleFailed(cause: nil).headline == "Send a message first, then rename the chat")
        #expect(Problem.titleFailed(cause: nil).tone == .warning)
        let failed = Problem.titleFailed(cause: Self.timedOut)
        #expect(failed.headline == "Couldn't rename this chat")
        #expect(failed.actions == [.tryAgain])
    }

    @Test func aFailedSearchNeverShowsTheSystemsWords() {
        let problem = Problem.searchContentFailed(cause: Self.timedOut)
        #expect(problem.tone == .warning)
        #expect(problem.cause == "Studio Mac didn't answer in time.")
        #expect(problem.explanation?.contains("NSURLErrorDomain") == false)
    }

    @Test func botsThatDidntAnswerASearchAreNamed() {
        #expect(Problem.searchBotSilent(bots: ["Ada"]).headline == "Ada didn't answer, so its chats aren't in these results")
        #expect(Problem.searchBotSilent(bots: ["Ada", "Lin"]).headline
            == "Ada and Lin didn't answer, so their chats aren't in these results")
    }

    @Test func modelOptionsThatDidntLoadOfferTryAgain() {
        let problem = Problem.modelOptionsFailed(cause: Self.timedOut)
        #expect(problem.headline == "Couldn't load the models")
        #expect(problem.actions == [.tryAgain])
    }
}
