import Foundation
import HermesPush

/// A chat's rows (`docs/errors.md` §8.1 sends, §8.2 runs, lost turns and providers, §8.3 refusals
/// and Up Next, §10.1 `file.refused`): the app's own sentences get their own rows instead of being
/// wrapped as a response the app doesn't understand (`chat.invalidWrap`), and Hermes's words keep
/// Hermes's words, with invisible and reordering characters shown (`VisibleText`).
extension Problem {
    // MARK: Sends (§8.1)

    /// The row for an error from a send, a load or any other chat call. Hermes's refusals, files it
    /// didn't take and the rest go to their own rows; everything else to `Problem.of(_:in:)`.
    public static func chat(_ error: any Error, in context: Context) -> Problem {
        switch error {
        case let problem as Problem: return problem
        case let error as FileRefusal: return fileRefused(error)
        case let error as HermesError where error.isRefusal: return refusal(error, in: context)
        case let error as GatewayRPCError:
            if let sent = SendRefusal(error) { return Self.refusal(sent) }
            return of(error, in: context)
        default: return of(error, in: context)
        }
    }

    /// A change to the chat that Hermes refused (a branch, a compaction): the reason in the app's
    /// words as the sentence it is, with the name for code Hermes gave in Details (§2.1).
    static func sessionRefused(_ refusal: SessionMutation.Refusal) -> Problem {
        let token = MachineToken.token(in: refusal.message)
        return Problem(
            "chat.invalidWrap", .chat, "§8.1", headline: VisibleText.of(refusal.localizedDescription),
            actions: token == nil ? [.tryAgain] : [.tryAgain, .copyDetails],
            detail: token.map { Detail(domain: "SessionMutation.Refusal", code: 0, method: refusal.operation, token: $0) })
    }

    /// A file that isn't text, over the API server, without Bot Mode.
    public static func notText(file: String, gateway: String) -> Problem {
        Problem(
            "chat.notText", .chat, "§8.1", tone: .refusal,
            headline: String(localized: "\(gateway) takes only text files without Bot Mode"),
            cause: String(localized: "“\(file)” isn't text. It stays in your message."),
            actions: [.setUpBotMode])
    }

    /// Add Key… or Sign In… from a turn while Bot Mode's socket is down.
    public static func noBotModeKey(gateway: String, signIn: Bool, provider: String?) -> Problem {
        let command = provider.map { "hermes auth add \($0) --type \(signIn ? "oauth" : "api-key")" } ?? "hermes model"
        return Problem(
            "chat.noBotModeKey", .chat, "§8.1",
            headline: signIn
                ? String(localized: "Bot Mode isn't connected, so the sign-in can't start from here")
                : String(localized: "Bot Mode isn't connected, so the key can't go to \(gateway) from here"),
            fix: [String(localized: "On \(gateway), run `\(command)`.")])
    }

    /// Four tries to open the chat on Bot Mode's backend failed: `cause` says why, when known.
    public static func attach(gateway: String, cause: Problem?) -> Problem {
        Problem(
            "chat.attach", .chat, "§8.1",
            headline: String(localized: "\(gateway) didn't open this chat"),
            cause: cause?.message ?? String(localized: "It's busy or still settling the last reply."),
            fix: [String(localized: "Your message is still in the composer.")],
            actions: [.tryAgain], detail: cause?.detail)
    }

    /// The send threw after the request may have landed. Send Again only where the chat was
    /// looked at and the message isn't in it.
    public static func unconfirmed(cause: Problem?, mayResend: Bool = false) -> Problem {
        Problem(
            "chat.unconfirmed", .chat, "§8.1", tone: .warning,
            headline: String(localized: "Couldn't tell whether Hermes got this message"),
            cause: cause.map(\.message),
            fix: [mayResend
                ? String(localized: "It may still show up. If it doesn't, send it again.")
                : String(localized: "Reload to see.")],
            actions: mayResend ? [.reload, .sendAgain] : [.reload], detail: cause?.detail)
    }

    /// Stop before the first event: Hermes may still have the message.
    public static var stoppedEarly: Problem {
        Problem(
            "chat.stoppedEarly", .chat, "§8.1", tone: .warning,
            headline: String(localized: "Stopped before Hermes answered"),
            fix: [String(localized: "It may still have this message: reload to see.")], actions: [.reload])
    }

    /// Re-attaching to a gateway chat failed mid-turn.
    public static func reattach(cause: Problem?) -> Problem {
        Problem(
            "chat.reattach", .chat, "§8.1", tone: .warning,
            headline: String(localized: "Couldn't reconnect to this chat"),
            cause: cause.map(\.message),
            fix: [String(localized: "Reload to see how it ended.")], actions: [.reload], detail: cause?.detail)
    }

    /// A reply the app really can't read (`chat.undecodable`, `chat.createMalformed`): the method
    /// goes in the details, never in the words.
    public static func undecodable(method: String) -> Problem {
        Problem(
            method == "session.create" ? "chat.createMalformed" : "chat.undecodable", .chat, "§8.1",
            headline: String(localized: "Hermes sent something this app can't read"),
            fix: [String(localized: "Update Hermes and this app.")],
            actions: [.copyDetails], detail: Detail(domain: "HermesError.invalidResponse", code: 0, method: method))
    }

    /// An answer to an approval or a question that didn't go, because the gateway isn't connected.
    public static func answerNotSent(gateway: String) -> Problem {
        Problem(
            "chat.answerNotSent", .chat, "§8.1", tone: .warning,
            headline: String(localized: "\(gateway) isn't connected, so that didn't go"),
            fix: [String(localized: "Answer again when it's back.")])
    }

    /// The chat couldn't be loaded or opened: its words name the chat, its cause and actions are
    /// the cause's own, and Try Again reloads.
    public static func loadFailed(_ cause: Problem) -> Problem {
        let actions = cause.actions.contains(.tryAgain) || cause.actions.contains(.checkAgain)
            ? cause.actions : [.tryAgain] + cause.actions
        return Problem(
            cause.id, cause.family, cause.section, tone: cause.tone == .refusal ? .refusal : .error,
            headline: String(localized: "Couldn't load this chat"),
            cause: cause.message, fix: cause.explanation.map { [$0] } ?? [], actions: actions,
            detail: cause.detail, fallback: cause.fallback)
    }

    // MARK: Runs (§8.2)

    /// `run.failed`: the row's own title says Hermes couldn't finish the reply, so the headline is
    /// the reason, said once: Hermes's error, when it sent one, or that it didn't say why. A run
    /// that may still be going (`canRetry` false) offers Reload, never a second copy. One Hermes
    /// says fails the same way again (`retryHelps` false: a policy refusal, a refused key, no
    /// credit) offers no Try Again.
    public static func runFailed(_ message: String?, canRetry: Bool = true, retryHelps: Bool = true) -> Problem {
        let reason = message.map(firstLine).flatMap { line -> String? in line.isEmpty ? nil : VisibleText.of(line) as String }
        let repeatsTitle = reason.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".")) }
            == runFailedTitle
        return Problem(
            "run.failed", .chat, "§8.2",
            headline: reason.flatMap { repeatsTitle ? nil : $0 } ?? String(localized: "Hermes didn't say why"),
            actions: !canRetry ? [.reload] : retryHelps ? [.tryAgain] : [])
    }

    /// The failure row's own title (`ProblemRow`), which no row under it repeats.
    static var runFailedTitle: String { String(localized: "Hermes couldn't finish this reply") }

    /// The same row with Send Again last: Hermes didn't confirm it got the message, so sending it
    /// again is the person's call, never automatic.
    public var offeringSendAgain: Problem {
        guard !actions.contains(.sendAgain) else { return self }
        return Problem(
            id, family, section, tone: tone, headline: headline, cause: cause, fix: fix,
            actions: actions + [.sendAgain], detail: detail, fallback: fallback, status: status)
    }

    /// The stream dropped and the run isn't finished.
    public static func streamClosed(cause: Problem?) -> Problem {
        Problem(
            "run.streamClosed", .chat, "§8.2",
            headline: String(localized: "The connection closed before Hermes finished"),
            cause: cause.map(\.message), fix: [String(localized: "Reload to see how it ended.")],
            actions: [.reload], detail: cause?.detail)
    }

    /// A held turn has no stored reply after three minutes.
    public static var heldNoReply: Problem {
        Problem(
            "run.heldNoReply", .chat, "§8.2", tone: .warning,
            headline: String(localized: "Hermes hasn't answered this here yet"),
            fix: [String(localized: "Reload to see whether it has.")], actions: [.reload])
    }

    /// A turn the app lost track of: the gateway couldn't be reached to look, or Hermes no longer
    /// has the reply.
    public static func lost(_ turn: LostTurn) -> Problem {
        switch turn {
        case .unreachable:
            return Problem(
                "run.lostUnreachable", .chat, "§8.2", tone: .warning,
                headline: String(localized: "Couldn't reach the gateway to see how this reply ended"),
                actions: [.reload])
        case .gone:
            return Problem(
                "run.lostGone", .chat, "§8.2",
                headline: String(localized: "Hermes no longer has this reply"),
                fix: [String(localized: "Send it again to get a new reply.")], actions: [.sendAgain])
        }
    }

    /// Stop was refused (`reached`) or couldn't reach the gateway.
    public static func stopFailed(gateway: String, reached: Bool) -> Problem {
        Problem(
            "run.stopFailed", .chat, "§8.2",
            headline: reached
                ? String(localized: "\(gateway) didn't stop this")
                : String(localized: "Couldn't reach \(gateway) to stop this"),
            cause: reached ? String(localized: "It's still running.") : String(localized: "It may still be running."),
            actions: [.stopAgain])
    }

    /// The model's provider can't answer. `canFix` is what the app can do from here: Bot Mode
    /// takes a key or starts a sign-in, and choosing a provider needs Bot Mode too. Otherwise the
    /// fix is the step to run on the gateway's computer.
    public static func provider(_ problem: ProviderProblem, gateway: String, canFix: Bool) -> Problem {
        let status = problem.status(gatewayName: gateway)
        let id: String
        let action: Action?
        switch problem.kind {
        case .notConfigured:
            id = "run.noProvider"
            action = canFix ? .chooseProvider : nil
        case .signIn:
            id = "run.providerSignIn"
            action = canFix && problem.signsInFromApp ? .signIn : nil
        case .key:
            id = "run.providerKey"
            action = canFix && problem.provider != nil ? .addKey : nil
        }
        let steps = status.steps.map { step in step.command.map { "\(step.text) `\($0)`" } ?? step.text }
        return Problem(
            id, .chat, "§8.2", headline: status.detail ?? String(localized: "The model's provider can't answer"),
            fix: steps, actions: (action.map { [$0] } ?? []) + [.tryAgain])
    }

    /// The provider's fix worked from the app: a key saved on the gateway, or a sign-in finished.
    /// The message itself still needs sending again.
    public static func providerFixed(gateway: String, signedIn: Bool) -> Problem {
        Problem(
            "run.providerFixed", .chat, "§8.2", tone: .warning,
            headline: signedIn ? String(localized: "Signed in again") : String(localized: "Key saved on \(gateway)"),
            fix: [String(localized: "Try again to send your message with it.")], actions: [.tryAgain])
    }

    // MARK: Refusals and Up Next (§8.3)

    /// Hermes refusing a message on `prompt.submit` (4090). A message that waits for the chat says
    /// when it goes; one Hermes may have says to look first; a reason the app doesn't know shows
    /// Hermes's own first line.
    public static func refusal(_ refusal: SendRefusal) -> Problem {
        switch refusal.reason {
        case .chatHeld:
            return Problem("refuse.waitsForChat", .chat, "§8.3", tone: .refusal, headline: refusal.line)
        case .ownerBusy:
            return Problem("refuse.ownerBusy", .chat, "§8.3", tone: .refusal, headline: refusal.line)
        case .atLimit:
            return Problem("refuse.atLimit", .chat, "§8.3", tone: .refusal, headline: refusal.line)
        case .gatewayWorkUnresolved:
            return Problem("refuse.settleOnGateway", .chat, "§8.3", tone: .refusal, headline: refusal.line)
        case .ownerUnconfirmed:
            return Problem("refuse.ownerUnconfirmed", .chat, "§8.3", tone: .refusal, headline: refusal.line, actions: [.reload])
        case .coordinationUnavailable, .other:
            let said = SendRefusal.firstLine(of: refusal.message).map { line -> String in VisibleText.of(line) }
            return Problem(
                "refuse.unknown", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes refused this message"),
                cause: said.map { String(localized: "Hermes said: “\($0)”") },
                actions: [.tryAgain, .copyDetails], detail: Detail(domain: "GatewayRPCError", code: 4090))
        }
    }

    /// Hermes refusing a message over the API server (a 409 or 429 with its reason, or a 503 store
    /// refusal it asks to be sent again), or the app's own photo limit. Try Again only where
    /// sending it again can help.
    public static func refusal(_ error: HermesError, in context: Context) -> Problem {
        guard case .server(let status, let code, let message) = error else { return of(error, in: context) }
        let detail = http(status)
        switch code {
        case "permission_denied":
            return Problem(
                "refuse.gatewayChat", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "This chat belongs to the gateway's own chats"),
                cause: String(localized: "It can't take a message over the API server."),
                fix: [String(localized: "Send it again when the connection to the gateway is back.")], detail: detail)
        case "queue_full":
            return Problem(
                "refuse.queueFull", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes already has as many messages waiting in this chat as it takes"),
                fix: [String(localized: "Send it again when some have run.")], actions: [.tryAgain], detail: detail)
        case "admission_conflict":
            return Problem(
                "refuse.settling", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes is settling another message in this chat"),
                fix: [String(localized: "Send it again in a moment.")], actions: [.tryAgain], detail: detail)
        case "not_found":
            return Problem(
                "refuse.chatGone", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes doesn't have this chat any more"),
                actions: [.newChatWithMessage], detail: detail)
        // These two also refuse an approval, an answer and Stop, so their words fit any request.
        case "storage_unavailable":
            return Problem(
                "refuse.storageBusy", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes couldn't save this chat just now"),
                fix: [String(localized: "Try again in a moment.")], actions: [.tryAgain], detail: detail)
        case "runtime_draining":
            return Problem(
                "refuse.draining", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "Hermes isn't taking requests right now"),
                cause: String(localized: "It's usually restarting."),
                fix: [String(localized: "Try again in a moment.")], actions: [.tryAgain], detail: detail)
        case "chain_moved":
            return Problem(
                "refuse.chatMoved", .chat, "§8.3", tone: .refusal,
                headline: String(localized: "This chat changed while Hermes was taking your message"),
                fix: [String(localized: "Send it again.")], actions: [.tryAgain], detail: detail)
        case HermesError.photoLimitCode:
            return Problem(
                "chat.photoLimit", .chat, "§8.1", tone: .refusal,
                headline: message ?? String(localized: "Hermes takes up to 10 photos per message"))
        default:
            if status == 429 { return of(error, in: context) }
            let said = message.map(firstLine).flatMap { line -> String? in
                line.isEmpty || looksLikePage(line) ? nil : VisibleText.of(line) as String
            }
            return Problem(
                "chat.refused", .chat, "§8.3", tone: .refusal,
                headline: said ?? String(localized: "Hermes refused this message"),
                actions: error.refusalOffersRetry ? [.tryAgain, .copyDetails] : [.copyDetails], detail: detail)
        }
    }

    // MARK: Files (§10.1)

    /// Hermes didn't take a file: the reason in plain words. Sending it again helps only when it
    /// arrived broken.
    public static func fileRefused(_ refusal: FileRefusal) -> Problem {
        Problem(
            "file.refused", .files, "§10.1", tone: .refusal,
            headline: refusal.errorDescription ?? refusal.message,
            fix: [String(localized: "Your message and the file are still in the composer.")],
            actions: refusal.reason == .damaged ? [.tryAgain] : [])
    }
}

/// A chat call can throw its own row (a file that isn't text, a key that can't go without Bot
/// Mode), so the sentence reaches the chat as written instead of as a response the app doesn't
/// understand. Only `Problem.chat(_:in:)` reads it back.
extension Problem: Error {}
