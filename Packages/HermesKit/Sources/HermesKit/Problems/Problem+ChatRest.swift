import Foundation
import HermesPush

/// The rest of a chat's rows (`docs/errors.md` §8.4 approvals and questions, §8.5 follow-ups,
/// helpers and background processes, §8.6 models, commands and search): an answer is shown as
/// given only once Hermes has it, a failure names its real cause in short, and Hermes's refusals
/// keep Hermes's words and are never red.
extension Problem {
    // MARK: Approvals and questions (§8.4)

    /// An answer that didn't reach Hermes (`approve.apiFailed`): the card comes back with the
    /// cause in short and Try Again. A refusal stays in Hermes's words (`approve.refused`).
    public static func answerFailed(_ cause: Problem) -> Problem {
        if cause.tone == .refusal { return answerRefused(cause.message) }
        return Problem(
            "approve.apiFailed", .chat, "§8.4",
            headline: String(localized: "Hermes didn't get your answer"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// Hermes refused the answer (`approve.refused`, `RunPrompts.swift`). Its words, with hidden
    /// characters shown; Try Again only where the words say so.
    public static func answerRefused(_ words: String) -> Problem {
        let visible = VisibleText.of(firstLine(words))
        let again = String(localized: " Try again.")
        let retries = visible.hasSuffix(again)
        // A headline ends without a period; `message` adds it back.
        var headline = retries ? String(visible.dropLast(again.count)) : visible
        if headline.hasSuffix("."), !headline.hasSuffix("..") { headline.removeLast() }
        return Problem(
            "approve.refused", .chat, "§8.4", tone: .refusal,
            headline: headline, actions: retries ? [.tryAgain] : [])
    }

    /// An approval whose run neither its event nor the turn named (`approve.noRun`): there's no
    /// `/v1/runs/{id}/approval` to send it to, so nothing goes and the card stays up. An older
    /// Hermes's session stream can leave both out. This request can't be answered at all, so the
    /// fix says what still helps: Stop, or update Hermes for the next one.
    public static var answerNoRun: Problem {
        Problem(
            "approve.noRun", .chat, "§8.4", tone: .warning,
            headline: String(localized: "Hermes didn't say which turn is waiting, so your answer didn't go"),
            fix: [String(localized: "This request can't be answered from the app. Stop the reply, or update Hermes so the next one can be.")])
    }

    /// An answer kept on this device until the gateway is back (`approve.queued`,
    /// `approve.noRoster`). It goes to that request only, if Hermes still waits for it. Once it
    /// has waited a while, `cause` is why the gateway or Bot Mode is away, as their own rows say it.
    public static func answerQueued(gateway: String, cause: Problem? = nil) -> Problem {
        Problem(
            "approve.queued", .chat, "§8.4", tone: .warning,
            headline: String(localized: "Your answer goes to \(gateway) when it's back"),
            cause: cause.map(shortCause(of:)), detail: cause?.detail)
    }

    /// The receipt line for an answer kept on this device: the headline, then the cause if any.
    public var receiptLine: String {
        [message, cause].compactMap { $0 }.joined(separator: " ")
    }

    /// Allow-all from a card, when `config.set` failed (`approve.yolo`). The setting stays as it was.
    public static func allowAllFailed(on: Bool, cause: Problem) -> Problem {
        Problem(
            "approve.yolo", .chat, "§8.4",
            headline: on
                ? String(localized: "Allow-all didn't turn on")
                : String(localized: "Allow-all didn't turn off"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// A connect request Hermes didn't confirm (`approve.connectionCard`): the card stays.
    public static func connectionAnswerFailed(_ cause: Problem) -> Problem {
        Problem(
            "approve.connectionCard", .chat, "§8.4",
            headline: String(localized: "Hermes didn't get your answer"),
            cause: shortCause(of: cause), fix: [String(localized: "The request is still open.")],
            actions: [.tryAgain], detail: cause.detail)
    }

    /// A command with invisible or reordering characters (`approve.hiddenMarks`), nil when it has
    /// none. Takes the command as decoded or as shown, with its marks already `⟨U+202E⟩`. Allow is
    /// still offered only where the whole command shows.
    public static func hiddenMarks(in command: String) -> Problem? {
        let shown = VisibleText.of(command)
        guard shown.contains(/⟨U\+[0-9A-F]{4,6}⟩/) else { return nil }
        return Problem(
            "approve.hiddenMarks", .chat, "§8.4", tone: .warning,
            headline: String(localized: "This command has hidden characters, shown as ⟨U+…⟩"),
            fix: [String(localized: "Check it before you allow it.")])
    }

    // MARK: Follow-ups, helpers and background processes (§8.5)

    /// Stop on a helper failed (`helper.stopAlert`): the title names the helper, the message the
    /// cause in short.
    public static func helperStopFailed(number: String, cause: Problem?) -> Problem {
        Problem(
            "helper.stopAlert", .chat, "§8.5",
            headline: String(localized: "Couldn't stop helper \(number)"),
            cause: cause.map(shortCause(of:)) ?? String(localized: "It had already finished."),
            detail: cause?.detail)
    }

    /// A note to a helper that didn't go (`helper.steerMissed`): a network failure, never "it
    /// finished" unless Hermes says so.
    public static func helperNoteFailed(number: String, cause: Problem) -> Problem {
        Problem(
            "helper.steerMissed", .chat, "§8.5",
            headline: String(localized: "Your note didn't reach helper \(number)"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// A steer whose answer was lost, with nothing from Hermes 30 seconds on
    /// (`follow.steerUnknown`). It's never sent again by itself: Hermes may have read it.
    public static func steerUnknown(gateway: String) -> Problem {
        Problem(
            "follow.steerUnknown", .chat, "§8.5", tone: .warning,
            headline: String(localized: "No word from \(gateway) on this note"))
    }

    /// The gateway didn't hold a message for the next turn (`follow.holdSilent`): it stays in the
    /// app's queue and sends from here. `cause` is the failure in short (`shortCause(of:)`).
    public static func holdKept(gateway: String, cause: String) -> Problem {
        Problem(
            "follow.holdSilent", .chat, "§8.5", tone: .warning,
            headline: String(localized: "Kept on this device: \(gateway) didn't take it"),
            cause: cause)
    }

    /// A Stop on a background process that didn't go (`process.stopSilent`).
    public static func processStopFailed(cause: Problem) -> Problem {
        Problem(
            "process.stopSilent", .chat, "§8.5",
            headline: String(localized: "Didn't stop"),
            cause: shortCause(of: cause), actions: [.stopAgain], detail: cause.detail)
    }

    // MARK: Models, commands and search (§8.6)

    /// A gateway command that didn't run (`cmd.failed`): Hermes's message, or the cause in short.
    /// Never empty.
    public static func commandFailed(name: String, cause: Problem) -> Problem {
        let short = shortCause(of: cause).trimmingCharacters(in: .whitespacesAndNewlines)
        return Problem(
            "cmd.failed", .chat, "§8.6", tone: cause.tone == .refusal ? .refusal : .error,
            headline: String(localized: "/\(name) didn't run"),
            cause: short.count > 1 ? short : String(localized: "Hermes didn't say why."),
            actions: [.tryAgain], detail: cause.detail)
    }

    /// The error from a gateway command, as its row: Hermes's own message when it gave one.
    public static func command(name: String, error: any Error, in context: Context) -> Problem {
        if let refused = error as? GatewayRPCError, !refused.message.isEmpty {
            let token = MachineToken.token(in: refused.message)
            return commandFailed(name: name, cause: Problem(
                "cmd.refused", .chat, "§8.6", tone: .refusal, headline: refusalWords(refused.message),
                detail: token.map { Detail(domain: "GatewayRPCError", code: refused.code, token: $0) }))
        }
        return commandFailed(name: name, cause: chat(error, in: context))
    }

    /// A command that runs over Bot Mode, on a gateway without it (`cmd.noBotMode`).
    public static func noBotModeCommand(name: String, headline: String? = nil) -> Problem {
        Problem(
            "cmd.noBotMode", .chat, "§8.6", tone: .warning,
            headline: headline
                ?? String(localized: "/\(name) runs over Bot Mode. Link this gateway's Hermes backend to use commands."),
            actions: [.setUpBotMode])
    }

    /// `/model` with a name the gateway doesn't have (`model.unknown`).
    public static func modelUnknown(name: String) -> Problem {
        Problem(
            "model.unknown", .chat, "§8.6", tone: .warning,
            headline: String(localized: "No model called “\(name)” on this gateway"),
            fix: [String(localized: "Choose one in the model picker, or type /model and a name from it.")])
    }

    /// `/reasoning` with a value that isn't a level (`model.reasoningSilent`).
    public static func reasoningInvalid(value: String, levels: [String]) -> Problem {
        Problem(
            "model.reasoningSilent", .chat, "§8.6", tone: .warning,
            headline: String(localized: "“\(value)” isn't a reasoning level"),
            fix: [String(localized: "Use \(levels.formatted(.list(type: .or))).")])
    }

    /// A model or reasoning switch the gateway didn't take (`model.switchSilent`): the chat keeps
    /// what it had, and a message sent with it went that way.
    public static func runSettingNotApplied(_ setting: String, cause: Problem) -> Problem {
        Problem(
            "model.switchSilent", .chat, "§8.6", tone: cause.tone == .refusal ? .refusal : .warning,
            headline: String(localized: "Couldn't switch to \(setting), so the chat keeps what it had"),
            cause: shortCause(of: cause), detail: cause.detail)
    }

    /// Clearing the goal didn't reach the gateway (`follow.goalClear`): Hermes still has it.
    public static func goalNotCleared(gateway: String, cause: Problem) -> Problem {
        Problem(
            "follow.goalClear", .chat, "§8.5", tone: cause.tone == .refusal ? .refusal : .warning,
            headline: String(localized: "\(gateway) still has this goal"),
            cause: shortCause(of: cause), detail: cause.detail)
    }

    /// `/title` that didn't rename the chat (`list.titleBlamed`): the empty-chat line only for a
    /// chat Hermes hasn't saved yet.
    public static func titleFailed(cause: Problem?) -> Problem {
        guard let cause else {
            return Problem(
                "list.titleBlamed", .chat, "§8.6", tone: .warning,
                headline: String(localized: "Send a message first, then rename the chat"))
        }
        return Problem(
            "list.titleBlamed", .chat, "§8.6",
            headline: String(localized: "Couldn't rename this chat"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// `/compact` that didn't compact (`list.compact`).
    public static func compactFailed(cause: Problem) -> Problem {
        Problem(
            "list.compact", .chat, "§8.6",
            headline: String(localized: "Couldn't compact this chat"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// The model picker's options didn't load (`model.options`).
    public static func modelOptionsFailed(cause: Problem) -> Problem {
        Problem(
            "model.options", .chat, "§8.6",
            headline: String(localized: "Couldn't load the models"),
            cause: shortCause(of: cause), actions: [.tryAgain], detail: cause.detail)
    }

    /// Full-text search failed, so the results are titles that match (`search.content`).
    public static func searchContentFailed(cause: Problem) -> Problem {
        Problem(
            "search.content", .chat, "§8.6", tone: .warning,
            headline: String(localized: "Couldn't search what was said, so these are titles that match"),
            cause: shortCause(of: cause), detail: cause.detail)
    }

    /// Bots that didn't answer a search, so their chats are left out (`search.botSilent`).
    public static func searchBotSilent(bots: [String]) -> Problem {
        let names = bots.formatted(.list(type: .and))
        return Problem(
            "search.botSilent", .chat, "§8.6", tone: .warning,
            headline: bots.count == 1
                ? String(localized: "\(names) didn't answer, so its chats aren't in these results")
                : String(localized: "\(names) didn't answer, so their chats aren't in these results"))
    }
}
