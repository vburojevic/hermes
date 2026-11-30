import Foundation
import Testing
@testable import HermesKit

/// Where Send takes the composer's words while Hermes asks a question (`ComposerRoute`,
/// `docs/quick-actions.md` §1 and §7). A blocking question reads no steer, so words that didn't
/// answer it used to go as a steer it never read and looked swallowed: Send answered only one
/// question in words, with nothing else in the draft.
@Suite("Where the composer's words go while Hermes asks")
struct ComposerAnswerRoutingTests {
    private func clarify(_ questions: [HermesRequest.Question], id: String = "srq-1") -> WaitingItem {
        .request(HermesRequest(id: id, method: "clarify", kind: .clarify(questions)))
    }

    private let stay = HermesRequest.Question(id: "stay", question: "Where should we stay?", choices: ["Old town", "By the river"])
    private let budget = HermesRequest.Question(id: "budget", question: "What's the nightly budget?")
    private let dates = HermesRequest.Question(id: "dates", question: "Which dates?", choices: ["May 3-6", "May 10-13"])
    private let extras = HermesRequest.Question(id: "extras", question: "What should it include?", choices: ["Breakfast", "Parking"], multiSelect: true)

    private var steps: [HermesRequest.Question] { [dates, stay, budget] }

    @Test func oneQuestionIsAnsweredByItsID() {
        let route = ComposerRoute.decide(shown: clarify([stay]), draft: .init())
        #expect(route == .answer(questionID: "stay"))
        #expect(route.answers)
        #expect(!route.sendsNext)
        #expect(route.answer("  Somewhere near the river \n") == .object(["answers": .object(["stay": .string("Somewhere near the river")])]))
        #expect(route.answer("   ") == nil)
    }

    /// The composer answers the step the card shows; Send saves it and the last one sends all.
    @Test func aStepOfSeveralQuestionsIsSavedAndTheLastSendsThemAll() {
        var card = ClarifySteps(questions: steps)
        #expect(ComposerRoute.decide(shown: clarify(steps), steps: card, draft: .init()) == .answerStep(number: 1, of: 3, questionID: "dates"))
        let firstWasLast = card.record("May 3-6")
        #expect(!firstWasLast)
        #expect(ComposerRoute.decide(shown: clarify(steps), steps: card, draft: .init()) == .answerStep(number: 2, of: 3, questionID: "stay"))
        let secondWasLast = card.record("Somewhere near the river")
        #expect(!secondWasLast)
        let last = ComposerRoute.decide(shown: clarify(steps), steps: card, draft: .init())
        #expect(last == .answerStep(number: 3, of: 3, questionID: "budget"))
        #expect(last.answers)
        let thirdWasLast = card.record("Under 150")
        #expect(thirdWasLast)
        #expect(card.result == .object(["answers": .object([
            "dates": .string("May 3-6"), "stay": .string("Somewhere near the river"), "budget": .string("Under 150"),
        ])]))
        #expect(card.given == ["May 3-6", "Somewhere near the river", "Under 150"])
        // Without the card's state yet, the composer answers the first step.
        #expect(ComposerRoute.decide(shown: clarify(steps), draft: .init()) == .answerStep(number: 1, of: 3, questionID: "dates"))
    }

    @Test func aQuestionOfSeveralPicksIsAnsweredOnItsCard() {
        #expect(ComposerRoute.decide(shown: clarify([extras]), draft: .init()) == .message(.onCard))
        // A step that takes several picks, too.
        var card = ClarifySteps(questions: [dates, extras, budget])
        let wasLast = card.record("May 3-6")
        #expect(!wasLast)
        let route = ComposerRoute.decide(shown: clarify([dates, extras, budget]), steps: card, draft: .init())
        #expect(route == .message(.onCard))
        #expect(!route.answers)
        #expect(route.answer("Breakfast") == nil)
    }

    @Test func anApprovalInFrontSendsNext() {
        let approval = ApprovalRequest(requestID: "r1", command: "rm -rf ./build", description: "Recursive delete", choices: [.once, .deny])
        let items = WaitingItem.all(approvals: [approval], requests: [HermesRequest(id: "srq-1", method: "clarify", kind: .clarify([stay]))])
        let shown = WaitingItem.shown(items, selected: nil)?.item
        let route = ComposerRoute.decide(shown: shown, draft: .init())
        #expect(route == .message(.approvalFirst))
        #expect(route.sendsNext)
        #expect(!route.answers)
        // Alone, too.
        #expect(ComposerRoute.decide(shown: .approval(approval), draft: .init()) == .message(.approvalFirst))
        // A command runs as it does anywhere.
        #expect(ComposerRoute.decide(shown: .approval(approval), draft: .init(isCommand: true)) == ComposerRoute.none)
    }

    @Test func aPictureOrAFileSendsNext() {
        let route = ComposerRoute.decide(shown: clarify([stay]), draft: .init(hasAttachments: true))
        #expect(route == .message(.attachment))
        #expect(route.sendsNext)
        #expect(ComposerRoute.decide(shown: clarify(steps), draft: .init(hasAttachments: true, hasQuote: true)) == .message(.attachment))
    }

    @Test func aQuoteSendsAsAMessage() {
        let route = ComposerRoute.decide(shown: clarify([stay]), draft: .init(hasQuote: true))
        #expect(route == .message(.quote))
        #expect(!route.sendsNext)
        #expect(!route.answers)
        #expect(ComposerRoute.decide(shown: clarify(steps), draft: .init(hasQuote: true)) == .message(.quote))
    }

    @Test func aCommandRunsAndTheQuestionStillWaits() {
        #expect(ComposerRoute.decide(shown: clarify([stay]), draft: .init(isCommand: true)) == .command)
        #expect(ComposerRoute.decide(shown: clarify([extras]), draft: .init(isCommand: true)) == .command)
        let sudo = WaitingItem.request(HermesRequest(id: "srq-2", method: "sudo", kind: .sudo(command: "sudo true")))
        #expect(ComposerRoute.decide(shown: sudo, draft: .init(isCommand: true)) == .command)
    }

    /// A password, a key, a login or a code is answered on its card. The composer's words are the
    /// person's own message, sent under the strip that says so; they never answer the ask.
    @Test func aSecretSudoVaultOrCodeAskTakesTheComposerAsAMessage() {
        let asks: [HermesRequest.Kind] = [
            .secret(envVar: "WEATHER_API_KEY", prompt: nil),
            .sudo(command: "sudo systemctl restart nginx"),
            .vaultUnlock(backend: "bitwarden", displayName: "Bitwarden"),
            .vaultSaveLogin(origin: "https://example.com", site: "example.com"),
            .vaultCode(site: "example.com", hint: "6 digits"),
        ]
        for kind in asks {
            let shown = WaitingItem.request(HermesRequest(id: "srq-9", method: "secret", kind: kind))
            let route = ComposerRoute.decide(shown: shown, draft: .init())
            #expect(route == .message(.onCard), "\(kind)")
            #expect(!route.answers)
            #expect(!route.sendsNext)
            #expect(route.answer("hunter2") == nil)
            // Never routed as the answer, whatever rides with the words.
            #expect(!ComposerRoute.decide(shown: shown, draft: .init(hasAttachments: true, hasQuote: true)).answers)
        }
    }

    /// The value typed into the card's own field goes by id and is never shown again: no settled
    /// card, no receipt that holds it (`ConversationModel.answer`).
    @Test func aSecretValueNeverReachesTheChat() {
        let value = "hunter2-correct-horse"
        let asks: [HermesRequest.Kind] = [
            .secret(envVar: "WEATHER_API_KEY", prompt: "Paste the key"),
            .sudo(command: "sudo true"),
            .vaultUnlock(backend: nil, displayName: "1Password"),
            .vaultSaveLogin(origin: nil, site: "example.com"),
            .vaultCode(site: nil, hint: nil),
        ]
        for kind in asks {
            let request = HermesRequest(id: "srq-5", method: "secret", kind: kind)
            #expect(kind.carriesSecret)
            #expect(SettledQuestion.local(request: request, result: .object(["value": .string(value)])) == nil)
            #expect(SettledQuestion.withdrawn(request: request, outcome: .timedOut(after: 60)) == nil)
        }
        #expect(!HermesRequest.Kind.clarify([stay]).carriesSecret)
    }

    @Test func nothingWaitingLeavesSendAsItIs() {
        #expect(ComposerRoute.decide(shown: nil, draft: .init()) == ComposerRoute.none)
        #expect(ComposerRoute.decide(shown: nil, draft: .init(hasAttachments: true, hasQuote: true, isCommand: true)) == ComposerRoute.none)
    }

    // MARK: What the strip says (`composerNotAnswer`)

    /// Where Send answers, or nothing waits, there's no strip, whatever is typed.
    @Test func noStripWhereSendAnswersOrNothingWaits() {
        let routes: [ComposerRoute] = [.none, .answer(questionID: "stay"), .answerStep(number: 1, of: 2, questionID: "dates")]
        for route in routes {
            #expect(route.strip(hasDraftText: true, sendNextPicked: true) == nil, "\(route)")
            #expect(route.strip(hasDraftText: false, sendNextPicked: false) == nil, "\(route)")
        }
    }

    /// A request answered on its card shows the strip from the first character, in any mode.
    @Test func onCardShowsFromTheFirstCharacter() {
        let route = ComposerRoute.message(.onCard)
        #expect(route.strip(hasDraftText: false, sendNextPicked: false) == nil)
        #expect(route.strip(hasDraftText: true, sendNextPicked: false) == .onCard)
        #expect(route.strip(hasDraftText: true, sendNextPicked: true) == .onCard)
    }

    /// An approval in front shows its strip only under Send Next; another mode's menu says what
    /// that mode does.
    @Test func approvalFirstShowsOnlyUnderSendNext() {
        let route = ComposerRoute.message(.approvalFirst)
        #expect(route.strip(hasDraftText: true, sendNextPicked: true) == .approvalFirst)
        #expect(route.strip(hasDraftText: true, sendNextPicked: false) == nil)
        #expect(route.strip(hasDraftText: false, sendNextPicked: true) == nil)
    }

    /// A quote, a picture, a file or a "/" shows the strip as soon as it's in the draft.
    @Test func aQuoteAnAttachmentOrACommandShowsAtOnce() {
        for route in [ComposerRoute.message(.quote), .message(.attachment)] {
            #expect(route.strip(hasDraftText: false, sendNextPicked: false) == .wordsOnly, "\(route)")
            #expect(route.strip(hasDraftText: true, sendNextPicked: true) == .wordsOnly, "\(route)")
        }
        #expect(ComposerRoute.command.strip(hasDraftText: false, sendNextPicked: false) == .command)
    }

    // MARK: What the dock says (`needsYouDock`)

    private func request(_ kind: HermesRequest.Kind, id: String = "srq-1") -> HermesRequest {
        HermesRequest(id: id, method: "clarify", kind: kind)
    }

    private func hint(
        _ request: HermesRequest, steps: ClarifySteps? = nil, draft: ComposerRoute.Draft = .init(),
        sentPast: Bool = false, hasDraftText: Bool = false, hasChips: Bool = false
    ) -> RequestDock.Hint {
        let route = ComposerRoute.decide(shown: .request(request), steps: steps, draft: draft)
        return RequestDock.hint(for: request, steps: steps, route: route, sentPast: sentPast, hasDraftText: hasDraftText, hasChips: hasChips)
    }

    /// `needsYouDockWords`: a picture, a file, a quote or a command in the draft, or just sent
    /// past the question until the draft has words again.
    @Test func theDockSaysAnswersAreWordsOnly() {
        let one = request(.clarify([stay]))
        #expect(hint(one, draft: .init(hasAttachments: true)) == .wordsOnly)
        #expect(hint(one, draft: .init(hasQuote: true)) == .wordsOnly)
        #expect(hint(one, draft: .init(isCommand: true)) == .wordsOnly)
        #expect(hint(one, sentPast: true) == .wordsOnly)
        // Words typed again: back to how it's answered.
        #expect(hint(one, sentPast: true, hasDraftText: true) == .pickOrType)
        // A request that takes no words never says so.
        let key = request(.secret(envVar: "WEATHER_API_KEY", prompt: nil))
        #expect(hint(key, draft: .init(hasAttachments: true)) == .openToAnswer)
        #expect(hint(key, sentPast: true) == .openToAnswer)
    }

    /// `needsYouDockStep` and `needsYouDockStepSaved`: the step on show, and how it's answered.
    @Test func theDockSaysWhichStepAndHowItsAnswered() {
        var card = ClarifySteps(questions: [dates, extras, budget])
        let all = request(.clarify([dates, extras, budget]))
        #expect(hint(all, steps: card) == .step(number: 1, of: 3, saved: false, how: .pickOrType))
        _ = card.record("May 3-6")
        #expect(hint(all, steps: card) == .step(number: 2, of: 3, saved: false, how: .picks))
        _ = card.record("Breakfast")
        card.savedFromComposer = true
        #expect(hint(all, steps: card) == .step(number: 3, of: 3, saved: true, how: .type))
        // Typing again drops "Answer saved."
        #expect(hint(all, steps: card, hasDraftText: true) == .step(number: 3, of: 3, saved: false, how: .type))
    }

    /// One question: several picks, chips, its choices, words, or its card alone.
    @Test func theDockSaysHowOneQuestionIsAnswered() {
        #expect(hint(request(.clarify([extras]))) == .picks)
        #expect(hint(request(.clarify([stay])), hasChips: true) == .orTypeOwn)
        #expect(hint(request(.clarify([stay]))) == .pickOrType)
        #expect(hint(request(.clarify([budget]))) == .type)
        #expect(hint(request(.sudo(command: "sudo true"))) == .openToAnswer)
    }
}
