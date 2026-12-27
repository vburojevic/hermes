import Foundation
import HermesPush

/// The rows for answers from a notification, widgets and the areas around chats
/// (`docs/errors.md` §13.2, §13.3, §14.4, §14.5 and §14.6): tasks, routines, skills, What Hermes
/// Learned, projects, the Board, checkpoints, memory, Passwords and the browser. Kept apart from `Problem.swift` so each
/// area owns its rows.
extension Problem {
    // MARK: Answers from a notification (§13.2)

    /// `push.notSent`: the answer never left this device, so nothing was answered.
    public static func pushAnswerNotSent(gateway: String) -> Problem {
        Problem(
            "push.notSent", .notifications, "§13.2", headline: String(localized: "Your answer didn't go out"),
            cause: String(localized: "\(gateway) didn't get it."), fix: [String(localized: "Open Hermes to answer.")])
    }

    /// `push.answerFailed` when Hermes was reached and said no, in its own words.
    public static func answerRefused(_ words: String, gateway: String) -> Problem {
        let words = firstLine(words)
        return Problem(
            "push.answerFailed", .notifications, "§13.2", tone: .refusal,
            headline: String(localized: "\(gateway) didn't take your answer"),
            cause: words.isEmpty ? String(localized: "Hermes didn't say why.") : words,
            fix: [String(localized: "Open Hermes to answer.")])
    }

    /// `push.answerFailed` for anything else: the §5 or §7.2 short cause of the error
    /// ("\(gateway) is offline", "Bot Mode needs you to sign in again"). `needsYou` is an
    /// approval or a question; a reply to a finished turn is "your reply".
    public static func answerFailed(_ error: any Error, gateway: String, needsYou: Bool, in context: Context) -> Problem {
        let base = Problem.of(error, in: context)
        return Problem(
            "push.answerFailed", .notifications, "§13.2",
            headline: needsYou ? String(localized: "Your answer didn't go out") : String(localized: "Your reply didn't go out"),
            cause: areaCause(base, in: context),
            fix: [needsYou ? String(localized: "Open Hermes to answer.") : String(localized: "Open Hermes to send it.")],
            detail: base.detail ?? detail(of: error))
    }

    /// `push.answerFailed` when this device no longer knows the notice's gateway (it was
    /// removed, or the notice carries none).
    public static func answerUnknownGateway(gateway: String?, device: ClientApp.Device = Context.thisDevice) -> Problem {
        let deviceWord = Context(device: device).deviceWord
        let cause = gateway.map { String(localized: "Hermes on this \(deviceWord) isn't connected to \($0).") }
            ?? String(localized: "Hermes on this \(deviceWord) doesn't know which gateway sent it.")
        return Problem(
            "push.answerFailed", .notifications, "§13.2", headline: String(localized: "Your answer didn't go out"),
            cause: cause, fix: [String(localized: "Open Hermes to answer.")])
    }

    /// `push.answerFailed` when the answer goes over Bot Mode and the gateway has none linked.
    public static func answerNoBotMode(gateway: String) -> Problem {
        Problem(
            "push.answerFailed", .notifications, "§13.2", headline: String(localized: "Your answer didn't go out"),
            cause: String(localized: "Answering from a notification needs Bot Mode on \(gateway)."),
            fix: [String(localized: "Open Hermes to answer.")])
    }

    // MARK: Widgets (§13.3)

    /// `widget.readFailed`: the widgets toolset couldn't be read, so the app doesn't know whether
    /// the plugin is there. Never "isn't installed": only a real absence says that.
    public static func widgetCheckFailed(_ error: any Error, bot: String, in context: Context) -> Problem {
        if let failure = error as? AppWidgetsClient.Failure { return widgetRead(failure, bot: bot) }
        let base = Problem.of(error, in: context)
        return Problem(
            "widget.readFailed", .widgets, "§13.3", headline: String(localized: "Couldn't check widgets on \(bot)"),
            cause: areaCause(base, in: context), fix: base.fix, actions: [.checkAgain, .copyDetails], detail: base.detail ?? detail(of: error))
    }

    // MARK: Tasks, routines, skills and What Hermes Learned (§14.4)

    /// `task.load`: the gateway's task list didn't load.
    public static func tasksLoad(_ error: any Error, in context: Context) -> Problem {
        loadFailed("task.load", "§14.4", headline: String(localized: "Couldn't load tasks"), error, in: context)
    }

    /// `routine.load`: a Bot's routines didn't load.
    public static func routinesLoad(_ error: any Error, in context: Context) -> Problem {
        loadFailed("routine.load", "§14.4", headline: String(localized: "Couldn't load routines"), error, in: context)
    }

    /// `routine.runsLoad`: a routine's past runs didn't load. With no error, Bot Mode isn't
    /// connected, which is the cause.
    public static func routineRunsLoad(_ error: (any Error)?, in context: Context) -> Problem {
        guard let error else {
            return Problem(
                "routine.runsLoad", .botMode, "§14.4", headline: String(localized: "Couldn't load past runs"),
                cause: String(localized: "Past runs need Bot Mode connected."), actions: [.tryAgain])
        }
        return loadFailed("routine.runsLoad", "§14.4", headline: String(localized: "Couldn't load past runs"), error, in: context)
    }

    /// `skill.list`: only a missing method blames the Hermes version; anything else is its own
    /// short cause. On a gateway without Bot Mode (`gatewayOnly`), `/v1/skills` answering 500 is a
    /// Hermes older than 0.23.6, whose list fails on its own (`skill.listOld`): Bot Mode's list
    /// works there, so the card offers it before Try Again.
    public static func skillsList(_ error: any Error, gatewayOnly: Bool = false, in context: Context) -> Problem {
        if isMissingMethod(error) {
            var context = context
            context.feature = context.feature ?? String(localized: "Skills")
            return versionGap(in: context, detail: detail(of: error))
        }
        if gatewayOnly, context.place == .gateway, case HermesError.server(status: 500, _, _) = error {
            return Problem(
                "skill.listOld", .connection, "§14.4", headline: String(localized: "Couldn't list skills"),
                cause: String(localized: "\(context.nameWord) runs a Hermes older than 0.23.6, which can't list skills on its own. Link Bot Mode, or update Hermes and try again."),
                fix: [updateFix], actions: [.linkBotMode, .tryAgain, .copyDetails], detail: detail(of: error))
        }
        return loadFailed("skill.list", "§14.4", headline: String(localized: "Couldn't list skills"), error, in: context)
    }

    /// `skill.toggle`: a skill's switch didn't save, so it went back. `enabled` is what the person
    /// asked for; the cause says why and that the skill is as it was.
    public static func skillToggle(_ error: any Error, skill: String, enabled: Bool, in context: Context) -> Problem {
        let base = Problem.of(error, in: context)
        let headline = enabled ? String(localized: "Couldn't turn on \(skill)") : String(localized: "Couldn't turn off \(skill)")
        let state = enabled ? String(localized: "It's still off.") : String(localized: "It's still on.")
        return Problem(
            "skill.toggle", base.family, "§14.4", tone: base.tone == .refusal ? .refusal : .error, headline: headline,
            cause: "\(areaCause(base, in: context)) \(state)", fix: base.fix, actions: [.tryAgain],
            detail: base.detail ?? detail(of: error), fallback: base.fallback)
    }

    /// `learned.load`: the graph didn't load. Over a graph that's already shown it's a note,
    /// "Couldn't refresh", so the shown graph is known to be old.
    public static func learnedLoad(_ error: any Error, learner: String, refreshing: Bool, in context: Context) -> Problem {
        let headline = refreshing ? String(localized: "Couldn't refresh") : String(localized: "What \(learner) learned isn't available")
        return loadFailed("learned.load", "§14.4", headline: headline, error, in: context)
    }

    // MARK: Projects, the Board, checkpoints and memory (§14.5)

    /// `board.load`: the Board's cards didn't load. `board` names a Bot's own board; the pill
    /// that shows it stays short, with the cause under Copy details.
    public static func boardLoad(_ error: any Error, board: String? = nil, in context: Context) -> Problem {
        let headline = board.map { String(localized: "Couldn't load cards from \($0)") } ?? String(localized: "Couldn't load cards")
        return loadFailed("board.load", "§14.5", headline: headline, error, in: context)
    }

    /// `memory.load`: memory didn't read.
    public static func memoryLoad(_ error: any Error, in context: Context) -> Problem {
        loadFailed("memory.load", "§14.5", headline: String(localized: "Couldn't read memory"), error, in: context)
    }

    /// `ckpt.load`: the checkpoint list didn't load. A refusal Hermes worded ("Checkpoints
    /// aren't taken for chats that run in a container.") is the cause as it said it.
    public static func checkpointsLoad(_ error: any Error, in context: Context) -> Problem {
        if let failure = CheckpointFailure(error: error) {
            let words = switch failure {
            case .refused(let words): words
            case .busy: String(localized: "Hermes is still working. You can undo when it stops.")
            }
            return Problem(
                "ckpt.load", .botMode, "§14.5", tone: .refusal, headline: String(localized: "Couldn't load checkpoints"),
                cause: words, detail: detail(of: error))
        }
        return loadFailed("ckpt.load", "§14.5", headline: String(localized: "Couldn't load checkpoints"), error, in: context)
    }

    /// `project.change`: creating, editing or moving a project failed. `verb` is what was asked
    /// ("create", "rename"). A gateway with no projects at all says so, with Update Hermes.
    public static func projectChange(_ error: any Error, verb: String, project: String, in context: Context) -> Problem {
        if isMissingMethod(error) {
            return Problem(
                "project.change", .botMode, "§14.5", headline: String(localized: "This version of Hermes has no projects"),
                fix: [String(localized: "Run `hermes update` on \(context.hostWord), then restart `hermes serve`.")],
                actions: [.update], detail: detail(of: error), status: String(localized: "Update Hermes"))
        }
        return loadFailed("project.change", "§14.5", headline: String(localized: "Couldn't \(verb) \(project)"), error, in: context)
    }

    /// `project.change` when the projects themselves didn't load: All Projects says so, with the
    /// short cause. A gateway with no projects shows its setup state instead.
    public static func projectsLoad(_ error: any Error, in context: Context) -> Problem {
        loadFailed("project.change", "§14.5", headline: String(localized: "Projects aren't available"), error, in: context)
    }

    /// `project.addFolder`: adding a folder as a project failed.
    public static func projectAddFolder(_ error: any Error, folder: String, in context: Context) -> Problem {
        loadFailed("project.addFolder", "§14.5", headline: String(localized: "Couldn't add \(folder)"), error, in: context)
    }

    // MARK: Passwords and the browser (§14.6)

    /// `pw.failed` when Passwords didn't read: what didn't happen, with the short cause.
    public static func passwordsLoad(_ error: any Error, gateway: String, in context: Context) -> Problem {
        loadFailed("pw.failed", "§14.6", headline: String(localized: "Couldn't read Passwords from \(gateway)"), error, in: context)
    }

    /// `browser.failed` when the browser settings didn't read.
    public static func browserSettingsLoad(_ error: any Error, gateway: String, in context: Context) -> Problem {
        loadFailed(
            "browser.failed", "§14.6", headline: String(localized: "Couldn't read the browser settings from \(gateway)"),
            error, in: context)
    }

    // MARK: Changes an area showed and put back (§14.4, §14.5, §14.6)

    /// The reason under a change that didn't take (`task.change`, `ckpt.restore`, the memory
    /// saves, `pw.unlock`, `learned.change`): Hermes's own words when it refused, otherwise the
    /// error's short cause (§7.2 for Bot Mode, §5 for the gateway), never a system error's text.
    public static func changeCause(_ error: any Error, in context: Context) -> String {
        areaCause(Problem.of(error, in: context), in: context)
    }

    /// What didn't happen and why, on one line. The app's own reasons start in lower case and
    /// follow a colon; a whole sentence, the app's or Hermes's, follows a full stop.
    public static func notDone(_ what: String, because reason: String) -> String {
        reason.first?.isUppercase == true
            ? String(localized: "\(what). \(reason)")
            : String(localized: "\(what): \(reason)")
    }

    // MARK: A widget's answer that couldn't go (§13.3)

    /// `widget.cantSend`: why the answer stayed on this device. `problem` is what keeps Bot Mode
    /// or the gateway down (§7.2, §5), when the app knows one; otherwise it isn't connected.
    public static func widgetNotSent(_ problem: Problem?, botMode: Bool, in context: Context) -> String {
        let cause = problem.map { areaCause($0, in: context) }
            ?? (botMode
                ? String(localized: "Bot Mode isn't connected right now.")
                : String(localized: "\(context.nameWord) isn't connected right now."))
        // The cause is a whole sentence (it may start with a name), so it follows a full stop.
        return String(localized: "Not sent. \(cause)")
    }

    // MARK: Push registration, Live Activities and the test notification (§13.1)

    /// Why Apple gave this device no push address (`push.notRegistered`), from the error
    /// `didFailToRegisterForRemoteNotifications` passed: never Apple's own text.
    public static func pushAddressCause(_ error: any Error) -> String {
        let failure = error as NSError
        switch (failure.domain, failure.code) {
        case (NSCocoaErrorDomain, 3010): return String(localized: "This simulator can't receive push.")
        case (NSCocoaErrorDomain, 3000): return String(localized: "This build isn't signed for push.")
        case (NSURLErrorDomain, _): return String(localized: "This device couldn't reach Apple.")
        default: return String(localized: "Apple didn't say why.")
        }
    }

    /// The row's words when Apple gave no push address: the cause, with domain and code for Copy
    /// details.
    public static func pushAddressFailed(_ error: any Error) -> (text: String, detail: Detail) {
        let text = String(localized: "Apple didn't give this device a push address. \(pushAddressCause(error))")
        return (text, detail(of: error))
    }

    /// Why a Live Activity didn't start (`push.liveActivities`), sorted by the app from
    /// ActivityKit's `ActivityAuthorizationError`, which HermesKit can't import.
    public enum ActivityRefusal: Sendable, Equatable {
        case off, tooMany, inBackground, other
    }

    public static func liveActivityFailed(_ refusal: ActivityRefusal) -> String {
        switch refusal {
        case .off: String(localized: "The last Live Activity didn't start: Live Activities are off for Hermes.")
        case .tooMany: String(localized: "The last Live Activity didn't start: too many are showing. End one and it shows next time.")
        case .inBackground: String(localized: "The last Live Activity didn't start: Hermes was in the background, and iOS starts them only while it's open.")
        case .other: String(localized: "The last Live Activity didn't start, and iOS didn't say why.")
        }
    }

    /// Send a Test that didn't arrive (`push.testFailed`): the plugin's own words when it
    /// refused, otherwise the short cause (§7.2 for Bot Mode, §5 for the gateway).
    public static func pushTestFailed(_ error: any Error, in context: Context) -> String {
        let cause: String
        switch error as? AppPushClient.Failure {
        case .refused(let words) where !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
            cause = VisibleText.of(firstLine(words))
        case .refused: cause = String(localized: "The app's push plugin refused without saying why.")
        case let failure?: cause = failure.errorDescription ?? ""
        case nil: cause = changeCause(error, in: context)
        }
        return String(localized: "The test didn't arrive. \(cause)")
    }

    // MARK: Helpers

    /// A read or change in one of these areas, worded as what didn't happen with the error's own
    /// short cause under it (§7.2 for Bot Mode, §5 for the gateway). Try Again always comes
    /// first; the cause's own fixes that work from anywhere (Edit Gateway, Copy details) stay,
    /// and its Check Again goes, since Try Again does the same here. A version gap is its own row.
    private static func loadFailed(_ id: String, _ section: String, headline: String, _ error: any Error, in context: Context) -> Problem {
        let base = Problem.of(error, in: context)
        if base.id.hasSuffix("versionGap") || base.id == "app.cancelled" { return base }
        let kept: Set<Action> = [.editGateway, .editBackend, .editSignIn, .copySteps, .copyDetails]
        let extra = base.actions.filter { kept.contains($0) || isSettingsOrPage($0) }
        return Problem(
            id, base.family, section, tone: base.tone == .refusal ? .refusal : .error, headline: headline,
            cause: areaCause(base, in: context), fix: base.fix, actions: [.tryAgain] + extra,
            detail: base.detail ?? detail(of: error), fallback: base.fallback)
    }

    /// The short cause under an area's own headline. A proxy's answer keeps who answered and with
    /// what status: its cause alone ("It's unavailable right now.") names nothing once the
    /// headline that said so is gone.
    static func areaCause(_ base: Problem, in context: Context) -> String {
        // Bot Mode's socket gone mid-call has only "Reconnecting…" for words, which under an
        // area's headline doesn't say why: name the drop, or that it wasn't connected yet.
        if base.id == "bot.closed" {
            return base.detail?.code == 4
                ? String(localized: "The connection to \(context.nameWord) dropped. Reconnecting…")
                : String(localized: "\(context.nameWord) isn't connected right now. Reconnecting…")
        }
        guard base.id == "conn.proxyError", let status = base.detail?.status else { return reason(base) }
        let name = context.nameWord
        return status == 503
            ? String(localized: "The server in front of \(name) answered 503: it's unavailable right now.")
            : String(localized: "The server in front of \(name) answered \(String(status)): Hermes didn't answer behind it.")
    }

    private static func isSettingsOrPage(_ action: Action) -> Bool {
        switch action {
        case .openSettings, .learnMore: true
        default: false
        }
    }
}

extension Problem.Action {
    /// Try Again, Retry or Check Again: where nothing probes, each reads the place again.
    public var readsAgain: Bool {
        switch self {
        case .tryAgain, .retry, .checkAgain: true
        default: false
        }
    }

    /// Edit Gateway, Edit Backend or Edit Sign-In: each opens the gateway's editor.
    public var editsGateway: Bool {
        switch self {
        case .editGateway, .editBackend, .editSignIn: true
        default: false
        }
    }
}
