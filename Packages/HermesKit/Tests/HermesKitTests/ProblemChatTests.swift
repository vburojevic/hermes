import Foundation
import Testing
@testable import HermesKit

/// A chat's rows (`docs/errors.md` §8.1–§8.3, §10.1 `file.refused`): the app's own sentences get
/// their own rows, Hermes's refusals keep Hermes's words and are never red, and Try Again shows
/// only where sending again can help.
@Suite("Problem: chat")
struct ProblemChatTests {
    private static let gateway = Problem.Context(host: "studio-mac", port: 8642, name: "Studio Mac", device: .iphone)

    private static func refusal(_ reason: String?, _ message: String) -> Problem {
        Problem.chat(
            GatewayRPCError(code: 4090, message: message, data: reason.map { .object(["reason": .string($0)]) }),
            in: gateway)
    }

    // MARK: Sends (§8.1)

    @Test func aFileThatIsntTextIsARefusalWithBotModeAsTheFix() {
        let problem = Problem.notText(file: "photo.heic", gateway: "Studio Mac")
        #expect(problem.id == "chat.notText")
        #expect(problem.tone == .refusal)
        #expect(problem.message == "Studio Mac takes only text files without Bot Mode.")
        #expect(problem.actions == [.setUpBotMode])
    }

    @Test func aRowTheChatThrowsComesBackAsWritten() {
        let thrown: any Error = Problem.noBotModeKey(gateway: "Studio Mac", signIn: false, provider: "anthropic")
        let problem = Problem.chat(thrown, in: Self.gateway)
        #expect(problem.id == "chat.noBotModeKey")
        #expect(problem.fix == ["On Studio Mac, run `hermes auth add anthropic --type api-key`."])
    }

    @Test func anUnconfirmedSendOffersSendAgainOnlyWhenTheChatWasChecked() {
        #expect(Problem.unconfirmed(cause: nil).actions == [.reload])
        #expect(Problem.unconfirmed(cause: nil, mayResend: true).actions == [.reload, .sendAgain])
        #expect(Problem.stoppedEarly.actions == [.reload])
    }

    @Test func aChatTheGatewayWouldntOpenNamesItAndKeepsTheMessage() {
        let thrown: any Error = Problem.attach(gateway: "Studio Mac", cause: nil)
        let problem = Problem.chat(thrown, in: Self.gateway)
        #expect(problem.id == "chat.attach")
        #expect(problem.message == "Studio Mac didn't open this chat.")
        #expect(problem.actions == [.tryAgain])
        let cause = Problem.of(GatewaySocket.Failure.notConnected, in: Self.gateway)
        #expect(Problem.attach(gateway: "Studio Mac", cause: cause).cause == cause.message)
    }

    @Test func aReplyTheAppCantReadKeepsTheMethodOutOfTheWords() {
        let problem = Problem.undecodable(method: "session.create")
        #expect(problem.id == "chat.createMalformed")
        #expect(!problem.message.contains("session.create"))
        #expect(problem.detail?.method == "session.create")
        #expect(Problem.undecodable(method: "prompt.submit").id == "chat.undecodable")
    }

    @Test func aChatThatWouldntLoadNamesTheChatAndKeepsTheCause() {
        let cause = Problem.of(HermesError.unreachable(host: "studio-mac", reason: .timedOut), in: Self.gateway)
        let problem = Problem.loadFailed(cause)
        #expect(problem.headline == "Couldn't load this chat")
        #expect(problem.cause == cause.message)
        #expect(problem.actions.first == cause.actions.first)
        #expect(problem.detail == cause.detail)
    }

    // MARK: Runs (§8.2)

    @Test func aFailedRunGivesHermesReasonOnceWithTryAgain() {
        let problem = Problem.runFailed("The provider is overloaded.\nTraceback: …")
        #expect(problem.id == "run.failed")
        #expect(problem.tone == .error)
        #expect(problem.message == "The provider is overloaded.")
        #expect(problem.explanation == nil)
        #expect(problem.actions == [.tryAgain])
        #expect(Problem.runFailed(nil, canRetry: false).actions == [.reload])
    }

    /// The row's title says Hermes couldn't finish the reply: the words under it never say it again.
    @Test func aFailedRunNeverRepeatsTheRowsTitle() {
        for message in [nil, "  ", "Hermes couldn't finish this reply.", "Hermes couldn't finish this reply"] {
            let problem = Problem.runFailed(message)
            #expect(problem.message == "Hermes didn't say why.")
            #expect(!problem.message.contains(Problem.runFailedTitle))
            #expect(problem.explanation == nil)
        }
    }

    /// A reason that quotes a whole sentence already ends one: no period follows the quote.
    @Test func aQuotedReasonGetsNoSecondPeriod() {
        #expect(Problem.runFailed("OpenRouter said: \"No result.\"").message == "OpenRouter said: \"No result.\"")
        #expect(Problem.runFailed("It stopped (out of credit!)").message == "It stopped (out of credit!)")
        #expect(Problem.runFailed("The model said \"no\"").message == "The model said \"no\".")
        #expect(Problem.runFailed("Rate limited (try later)").message == "Rate limited (try later).")
    }

    @Test func sendAgainComesLastAndOnlyOnce() {
        let problem = Problem.runFailed("x").offeringSendAgain
        #expect(problem.actions == [.tryAgain, .sendAgain])
        #expect(problem.offeringSendAgain.actions == problem.actions)
    }

    @Test func aFailedRunShowsInvisibleCharacters() {
        let problem = Problem.runFailed("rm \u{202E}fdp.exe")
        #expect(problem.headline == "rm ⟨U+202E⟩fdp.exe")
    }

    @Test func lostTurnsSayWhatHappenedAndWhatHelps() {
        #expect(Problem.lost(.unreachable).actions == [.reload])
        #expect(Problem.lost(.gone).actions == [.sendAgain])
        #expect(Problem.lost(.gone).message == "Hermes no longer has this reply.")
    }

    @Test func stopFailuresOfferStopAgain() {
        let refused = Problem.stopFailed(gateway: "Studio Mac", reached: true)
        #expect(refused.message == "Studio Mac didn't stop this.")
        #expect(refused.cause == "It's still running.")
        #expect(refused.actions == [.stopAgain])
        #expect(Problem.stopFailed(gateway: "Studio Mac", reached: false).headline == "Couldn't reach Studio Mac to stop this")
    }

    @Test func aProviderFixShowsOnlyWhatTheAppCanDo() {
        let key = ProviderProblem(kind: .key(envVar: nil), provider: "anthropic", providerLabel: "Anthropic")
        #expect(Problem.provider(key, gateway: "Studio Mac", canFix: true).actions == [.addKey, .tryAgain])
        #expect(Problem.provider(key, gateway: "Studio Mac", canFix: false).actions == [.tryAgain])
        #expect(Problem.provider(key, gateway: "Studio Mac", canFix: true).id == "run.providerKey")
        #expect(Problem.provider(key, gateway: "Studio Mac", canFix: true).fix.contains { $0.contains("`hermes auth add anthropic --type api-key`") })

        let none = Problem.provider(ProviderProblem(kind: .notConfigured), gateway: "Studio Mac", canFix: true)
        #expect(none.id == "run.noProvider")
        #expect(none.actions == [.chooseProvider, .tryAgain])

        let signIn = ProviderProblem(kind: .signIn, provider: "anthropic")
        #expect(Problem.provider(signIn, gateway: "Studio Mac", canFix: true).actions == [.tryAgain])
        let deviceCode = ProviderProblem(kind: .signIn, provider: "nous")
        #expect(Problem.provider(deviceCode, gateway: "Studio Mac", canFix: true).actions == [.signIn, .tryAgain])
    }

    @Test func aFixedProviderLeavesOnlyTryAgain() {
        let saved = Problem.providerFixed(gateway: "Studio Mac", signedIn: false)
        #expect(saved.message == "Key saved on Studio Mac.")
        #expect(saved.actions == [.tryAgain])
        #expect(Problem.providerFixed(gateway: "Studio Mac", signedIn: true).headline == "Signed in again")
    }

    // MARK: Refusals (§8.3)

    @Test func aMessageThatWaitsForTheChatIsARefusalWithoutTryAgain() {
        let problem = Self.refusal("SESSION_OWNER_BUSY", "Session is busy.")
        #expect(problem.id == "refuse.ownerBusy")
        #expect(problem.tone == .refusal)
        #expect(problem.actions.isEmpty)
        #expect(problem.headline.hasSuffix("."))
        #expect(Self.refusal("SESSION_OWNER_UNCONFIRMED", "x").actions == [.reload])
    }

    @Test func anUnknownRefusalQuotesHermesWithInvisibleCharactersShown() {
        let problem = Self.refusal("SESSION_SOMETHING_NEW", "Down for maintenance \u{202E}now\nDetails: …")
        #expect(problem.id == "refuse.unknown")
        #expect(problem.tone == .refusal)
        #expect(problem.message == "Hermes refused this message.")
        #expect(problem.cause == "Hermes said: “Down for maintenance ⟨U+202E⟩now”")
        #expect(problem.actions.first == .tryAgain)
        #expect(problem.detail?.code == 4090)
    }

    /// Hermes's own line reads the same wherever it shows: the row, and the Up Next note.
    @Test func hermesRefusalLineShowsInvisibleCharactersInUpNext() throws {
        let error = GatewayRPCError(
            code: 4090, message: "Paused \u{202E}now\nDetails: …", data: .object(["reason": .string("SESSION_SOMETHING_NEW")]))
        let refusal = try #require(SendRefusal(error))
        #expect(refusal.line == "Paused ⟨U+202E⟩now")
        #expect(UpNextNote.refused(refusal).line(gateway: "Studio Mac") == "Paused ⟨U+202E⟩now")
    }

    @Test func aRefusalThatOnlyTheGatewayCanSettleHasNoMarkup() {
        let problem = Self.refusal("SESSION_NOT_OWNED", "Unfinished work in the durable queue.")
        #expect(problem.id == "refuse.settleOnGateway")
        #expect(!problem.headline.contains("`"))
    }

    @Test func storeRefusalsOfferTryAgainOnlyWhereItCanHelp() {
        func store(_ code: String, status: Int = 409) -> Problem {
            Problem.chat(HermesError.server(status: status, code: code, message: "x"), in: Self.gateway)
        }
        #expect(store("queue_full").actions == [.tryAgain])
        #expect(store("admission_conflict").actions == [.tryAgain])
        #expect(store("not_found").actions == [.newChatWithMessage])
        #expect(store("permission_denied").actions.isEmpty)
        #expect(store("queue_full").tone == .refusal)
    }

    /// The 503s Hermes asks to be sent again read in words, never as their code, as a refusal with
    /// Try Again, in the chat and wherever else the error shows.
    @Test(arguments: [
        ("storage_unavailable", "refuse.storageBusy", "Hermes couldn't save this chat just now"),
        ("runtime_draining", "refuse.draining", "Hermes isn't taking requests right now"),
        ("chain_moved", "refuse.chatMoved", "This chat changed while Hermes was taking your message"),
    ])
    func retryableStoreRefusalsOfferTryAgain(code: String, id: String, headline: String) {
        let error = HermesError.server(status: 503, code: code, message: code)
        let problem = Problem.chat(error, in: Self.gateway)
        #expect(problem.id == id)
        #expect(problem.tone == .refusal)
        #expect(problem.headline == headline)
        #expect(!problem.message.contains(code))
        #expect(problem.actions == [.tryAgain])
        let elsewhere = Problem.of(error, in: Self.gateway)
        #expect(elsewhere.id == "chat.refused")
        #expect(elsewhere.tone == .refusal)
        #expect(!elsewhere.headline.contains(code))
        #expect(elsewhere.actions == [.tryAgain])
        // A refusal sending again can't help keeps no Try Again there.
        #expect(Problem.of(HermesError.server(status: 409, code: "not_found", message: "not_found"), in: Self.gateway).actions.isEmpty)
    }

    /// Hermes refuses an approval, a question's answer and Stop with the same busy-store and
    /// retiring-runtime 503s as a message: wherever they show, the words don't speak of sending.
    @Test(arguments: ["storage_unavailable", "runtime_draining"])
    func storeRefusalsOfAnswersDontSpeakOfMessages(code: String) {
        let error = HermesError.server(status: 503, code: code, message: code)
        let answer = Problem.answerFailed(Problem.of(error, in: Self.gateway))
        #expect(answer.id == "approve.refused")
        let fromNotification = Problem.answerRefused(error.errorDescription ?? "", gateway: "Studio")
        let shown = [
            Problem.chat(error, in: Self.gateway).message, Problem.chat(error, in: Self.gateway).fix.joined(),
            answer.message, fromNotification.cause ?? "", error.errorDescription ?? "",
        ]
        for words in shown {
            #expect(!words.isEmpty)
            #expect(!words.contains("Send it again"))
            #expect(!words.contains("message"))
            #expect(!words.contains(code))
        }
    }

    @Test func aRefusalWithHermesOwnWordsKeepsThemVisible() {
        let problem = Problem.chat(HermesError.refused("Not now \u{200B}please"), in: Self.gateway)
        #expect(problem.id == "chat.refused")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "Not now ⟨U+200B⟩please")
    }

    @Test func thePhotoLimitIsARefusalWithTheAppsWords() {
        let problem = Problem.chat(PromptSubmitContract.photoLimitRefusal, in: Self.gateway)
        #expect(problem.id == "chat.photoLimit")
        #expect(problem.tone == .refusal)
        #expect(problem.actions.isEmpty)
    }

    // MARK: Files (§10.1)

    @Test func aRefusedFileSaysWhyAndOffersTryAgainOnlyWhenItArrivedBroken() {
        let full = Problem.chat(FileRefusal(name: "notes.csv", reason: .diskFull, message: "[Errno 28] No space left"), in: Self.gateway)
        #expect(full.id == "file.refused")
        #expect(full.tone == .refusal)
        #expect(full.message == "Hermes couldn't save “notes.csv”: its computer is out of disk space.")
        #expect(full.actions.isEmpty)
        let broken = Problem.of(FileRefusal(name: "notes.csv", reason: .damaged, message: "invalid data_url payload"))
        #expect(broken.actions == [.tryAgain])
    }
}
