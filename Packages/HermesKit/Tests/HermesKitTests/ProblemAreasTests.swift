import Foundation
import Testing
@testable import HermesKit

/// Answers from a notification, widgets and the areas around chats say what failed and why
/// (`docs/errors.md` §13.2, §13.3, §14.4, §14.5, §14.6). The strings are the catalog's, so a drift on
/// either side fails a test.
@Suite("Problems in notifications, widgets and the areas around chats")
struct ProblemAreasTests {
    private static let gateway = Problem.Context(host: "mac-studio.local", port: 8642, name: "Studio", device: .iphone)
    private static let backend = Problem.Context(place: .backend, host: "mac-studio.local", port: 9119, name: "Studio", device: .iphone)
    private static let offline = HermesError.unreachable(host: "mac-studio.local", reason: .offline)

    // MARK: Answers from a notification (§13.2)

    @Test func anAnswerThatNeverWentOutIsNotCalledAnswered() {
        let problem = Problem.pushAnswerNotSent(gateway: "Studio")
        #expect(problem.id == "push.notSent")
        #expect(problem.section == "§13.2")
        #expect(problem.headline == "Your answer didn't go out")
        #expect(problem.explanation == "Studio didn't get it. Open Hermes to answer.")
        #expect(!problem.headline.contains("Already answered"))
    }

    @Test func aRefusalIsHermesSayingNoNotBeingUnreachable() {
        let problem = Problem.answerRefused("approval not pending\nTraceback…", gateway: "Studio")
        #expect(problem.id == "push.answerFailed")
        #expect(problem.tone == .refusal)
        #expect(problem.headline == "Studio didn't take your answer")
        #expect(problem.cause == "approval not pending")
        #expect(!problem.headline.contains("Couldn't reach"))
        #expect(Problem.answerRefused("  ", gateway: "Studio").cause == "Hermes didn't say why.")
    }

    @Test func anyOtherFailureGivesItsShortCause() {
        let offline = Problem.answerFailed(Self.offline, gateway: "Studio", needsYou: true, in: Self.gateway)
        #expect(offline.headline == "Your answer didn't go out")
        #expect(offline.cause == "This iPhone is offline.")
        #expect(offline.explanation?.hasSuffix("Open Hermes to answer.") == true)
        #expect(offline.detail?.domain == NSURLErrorDomain)

        let signIn = Problem.answerFailed(BackendClient.Failure.signInRequired, gateway: "Studio", needsYou: false, in: Self.backend)
        #expect(signIn.headline == "Your reply didn't go out")
        #expect(signIn.cause?.isEmpty == false)
        #expect(signIn.cause?.hasPrefix("Bot Mode: ") == false)
        #expect(signIn.fix == ["Open Hermes to send it."])
    }

    @Test func anUnknownGatewayOrNoBotModeSaysSo() {
        #expect(Problem.answerUnknownGateway(gateway: "Studio", device: .iphone).cause == "Hermes on this iPhone isn't connected to Studio.")
        #expect(Problem.answerUnknownGateway(gateway: nil, device: .mac).cause == "Hermes on this Mac doesn't know which gateway sent it.")
        #expect(Problem.answerNoBotMode(gateway: "Studio").cause == "Answering from a notification needs Bot Mode on Studio.")
    }

    // MARK: Widgets (§13.3)

    @Test func aFailedWidgetsReadIsNeverAMissingPlugin() {
        let problem = Problem.widgetCheckFailed(Self.offline, bot: "Studio", in: Self.gateway)
        #expect(problem.id == "widget.readFailed")
        #expect(problem.headline == "Couldn't check widgets on Studio")
        #expect(problem.cause == "This iPhone is offline.")
        #expect(problem.actions.first == .checkAgain)
        #expect(problem.cause?.contains("isn't installed") == false)

        let missing = Problem.widgetCheckFailed(AppWidgetsClient.Failure.notInstalled, bot: "Studio", in: Self.gateway)
        #expect(missing.cause == "The Hermes widgets plugin isn't installed there.")
    }

    // MARK: Lists (§14.4, §14.5)

    @Test func aListThatDidntLoadSaysWhyAndTriesAgain() {
        let tasks = Problem.tasksLoad(Self.offline, in: Self.gateway)
        #expect(tasks.id == "task.load")
        #expect(tasks.section == "§14.4")
        #expect(tasks.headline == "Couldn't load tasks")
        #expect(tasks.cause == "This iPhone is offline.")
        #expect(tasks.fix == ["Connect to Wi-Fi or Mobile Data. Hermes connects again by itself."])
        #expect(tasks.actions.first == .tryAgain)
        #expect(!tasks.actions.contains(.checkAgain))
        #expect(tasks.tone == .error)

        let board = Problem.boardLoad(BackendClient.Failure.http(500, "Database is locked"), board: "Atlas", in: Self.backend)
        #expect(board.id == "board.load")
        #expect(board.section == "§14.5")
        #expect(board.headline == "Couldn't load cards from Atlas")
        #expect(board.cause == "Database is locked.")
        #expect(Problem.boardLoad(Self.offline, in: Self.backend).headline == "Couldn't load cards")

        #expect(Problem.memoryLoad(Self.offline, in: Self.backend).headline == "Couldn't read memory")
        #expect(Problem.routinesLoad(Self.offline, in: Self.backend).id == "routine.load")
        #expect(Problem.checkpointsLoad(Self.offline, in: Self.backend).headline == "Couldn't load checkpoints")
    }

    @Test func aProxyAnswerWithNoWordsNamesWhoAnsweredAndTheStatus() {
        let tasks = Problem.tasksLoad(HermesError.server(status: 503, code: nil, message: nil), in: Self.gateway)
        #expect(tasks.headline == "Couldn't load tasks")
        #expect(tasks.cause == "The server in front of Studio answered 503: it's unavailable right now.")
        #expect(tasks.detail?.status == 503)

        let board = Problem.boardLoad(BackendClient.Failure.http(502, nil), in: Self.backend)
        #expect(board.cause == "The server in front of Studio answered 502: Hermes didn't answer behind it.")

        let answer = Problem.answerFailed(BackendClient.Failure.http(503, nil), gateway: "Studio", needsYou: true, in: Self.backend)
        #expect(answer.headline == "Your answer didn't go out")
        #expect(answer.cause == "The server in front of Studio answered 503: it's unavailable right now.")
        #expect(answer.explanation == "The server in front of Studio answered 503: it's unavailable right now. Open Hermes to answer.")
    }

    @Test func aRawSystemErrorNeverReachesTheCard() {
        let error = NSError(domain: NSCocoaErrorDomain, code: 4865, userInfo: [NSLocalizedDescriptionKey: "The data couldn't be read because it is missing."])
        let problem = Problem.tasksLoad(error, in: Self.gateway)
        #expect(problem.cause?.contains("couldn't be read because") == false)
        #expect(problem.detail == Problem.Detail(domain: NSCocoaErrorDomain, code: 4865))
    }

    @Test func pastRunsWithoutBotModeSayThatAndOtherwiseTheirCause() {
        let down = Problem.routineRunsLoad(nil, in: Self.backend)
        #expect(down.cause == "Past runs need Bot Mode connected.")
        #expect(down.actions == [.tryAgain])
        let up = Problem.routineRunsLoad(BackendClient.Failure.http(500, "cron store unreadable"), in: Self.backend)
        #expect(up.headline == "Couldn't load past runs")
        #expect(up.cause == "cron store unreadable.")
    }

    @Test func onlyAMissingMethodBlamesTheHermesVersion() {
        let gap = Problem.skillsList(GatewayRPCError(code: -32601, message: "Method not found"), in: Self.backend)
        #expect(gap.id == "bot.versionGap")
        #expect(gap.headline == "Skills needs a newer Hermes on mac-studio.local")

        let offline = Problem.skillsList(Self.offline, in: Self.backend)
        #expect(offline.id == "skill.list")
        #expect(offline.headline == "Couldn't list skills")
        #expect(offline.cause?.contains("version") == false)
    }

    @Test func learnedSaysCouldntRefreshOverAShownGraph() {
        let first = Problem.learnedLoad(Self.offline, learner: "Atlas", refreshing: false, in: Self.backend)
        #expect(first.headline == "What Atlas learned isn't available")
        let again = Problem.learnedLoad(Self.offline, learner: "Atlas", refreshing: true, in: Self.backend)
        #expect(again.headline == "Couldn't refresh")
        #expect(again.cause == first.cause)
    }

    @Test func aCheckpointRefusalIsHermesWords() {
        let problem = Problem.checkpointsLoad(GatewayRPCError(code: 5020, message: "unsupported_terminal_backend"), in: Self.backend)
        #expect(problem.tone == .refusal)
        #expect(problem.cause == "Checkpoints aren't taken for chats that run in a container.")

        let busy = Problem.checkpointsLoad(GatewayRPCError(code: 4009, message: "session_busy"), in: Self.backend)
        #expect(busy.tone == .refusal)
        #expect(busy.cause == "Hermes is still working. You can undo when it stops.")
    }

    @Test func passwordsAndTheBrowserSayWhyTheyDidntRead() {
        let passwords = Problem.passwordsLoad(Self.offline, gateway: "Studio", in: Self.backend)
        #expect(passwords.id == "pw.failed")
        #expect(passwords.section == "§14.6")
        #expect(passwords.headline == "Couldn't read Passwords from Studio")
        #expect(passwords.cause == "This iPhone is offline.")
        #expect(passwords.actions.first == .tryAgain)

        let browser = Problem.browserSettingsLoad(BackendClient.Failure.http(500, "Config unreadable"), gateway: "Studio", in: Self.backend)
        #expect(browser.id == "browser.failed")
        #expect(browser.headline == "Couldn't read the browser settings from Studio")
        #expect(browser.cause == "Config unreadable.")
    }

    @Test func theActionsThatReadAgainOrEditTheGateway() {
        let reads: [Problem.Action] = [.tryAgain, .retry, .checkAgain]
        let readAgain = reads.filter { $0.readsAgain }
        #expect(readAgain == reads)
        #expect(!Problem.Action.copyDetails.readsAgain)
        let edits: [Problem.Action] = [.editGateway, .editBackend, .editSignIn]
        let editing = edits.filter { $0.editsGateway }
        #expect(editing == edits)
        #expect(!Problem.Action.tryAgain.editsGateway)
    }

    @Test func projectsSayWhatFailedAndANoProjectsHermesSaysUpdate() {
        let change = Problem.projectChange(Self.offline, verb: "rename", project: "Site", in: Self.backend)
        #expect(change.id == "project.change")
        #expect(change.headline == "Couldn't rename Site")
        #expect(change.cause == "This iPhone is offline.")

        let none = Problem.projectChange(GatewayRPCError(code: -32601, message: "Method not found"), verb: "create", project: "Site", in: Self.backend)
        #expect(none.headline == "This version of Hermes has no projects")
        #expect(none.actions == [.update])

        let load = Problem.projectsLoad(Self.offline, in: Self.backend)
        #expect(load.headline == "Projects aren't available")
        #expect(load.cause == "This iPhone is offline.")

        let folder = Problem.projectAddFolder(Self.offline, folder: "site", in: Self.backend)
        #expect(folder.id == "project.addFolder")
        #expect(folder.headline == "Couldn't add site")
        #expect(folder.actions.first == .tryAgain)
    }

    // MARK: Changes that didn't take (§14.4, §14.5, §14.6)

    @Test func aChangeThatDidntTakeKeepsHermesWordsAndOtherwiseTheShortCause() {
        let refused = HermesError.server(status: 400, code: nil, message: "Job not found")
        #expect(Problem.changeCause(refused, in: Self.gateway) == "Job not found")
        #expect(Problem.changeCause(Self.offline, in: Self.gateway) == "This iPhone is offline.")
        let system = Problem.changeCause(URLError(.notConnectedToInternet), in: Self.gateway)
        #expect(!system.isEmpty)
        #expect(!system.contains("appears to be offline"))
        // Bot Mode's socket cut mid-call names the drop, never "Reconnecting…" alone.
        let cut = GatewaySocket.dropped(NSError(domain: NSPOSIXErrorDomain, code: 57), host: "mac-studio.local")
        #expect(Problem.changeCause(cut, in: Self.backend) == "The connection to Studio dropped. Reconnecting…")
        #expect(Problem.changeCause(GatewaySocket.Failure.notConnected, in: Self.backend)
            == "Studio isn't connected right now. Reconnecting…")

        let undone = RefusedChange("Couldn't pause Backup", error: Self.offline, in: Self.gateway)
        #expect(undone.message == "This iPhone is offline. It's back as it was.")
        let kept = RefusedChange("Couldn't run Backup", error: Self.offline, in: Self.gateway, undone: false)
        #expect(kept.message == "This iPhone is offline.")
    }

    // MARK: Push registration, Live Activities and the test (§13.1)

    @Test func noPushAddressSaysWhyAndKeepsAppleCodeForDetails() {
        let simulator = NSError(domain: NSCocoaErrorDomain, code: 3010)
        #expect(Problem.pushAddressCause(simulator) == "This simulator can't receive push.")
        #expect(Problem.pushAddressCause(NSError(domain: NSCocoaErrorDomain, code: 3000)) == "This build isn't signed for push.")
        #expect(Problem.pushAddressCause(URLError(.timedOut)) == "This device couldn't reach Apple.")
        #expect(Problem.pushAddressCause(NSError(domain: "APSErrorDomain", code: 7)) == "Apple didn't say why.")
        let failed = Problem.pushAddressFailed(simulator)
        #expect(failed.text == "Apple didn't give this device a push address. This simulator can't receive push.")
        #expect(failed.detail == Problem.Detail(domain: NSCocoaErrorDomain, code: 3010))
    }

    @Test func aLiveActivityThatDidntStartSaysWhy() {
        let refusals: [Problem.ActivityRefusal] = [.off, .tooMany, .inBackground, .other]
        let lines = refusals.map(Problem.liveActivityFailed)
        #expect(Set(lines).count == refusals.count)
        #expect(lines.allSatisfy { $0.hasPrefix("The last Live Activity didn't start") })
        #expect(Problem.liveActivityFailed(.off) == "The last Live Activity didn't start: Live Activities are off for Hermes.")
    }

    @Test func aTestThatDidntArriveSaysWhy() {
        #expect(Problem.pushTestFailed(Self.offline, in: Self.backend) == "The test didn't arrive. This iPhone is offline.")
        #expect(Problem.pushTestFailed(AppPushClient.Failure.refused("unknown device"), in: Self.backend)
            == "The test didn't arrive. unknown device")
        #expect(Problem.pushTestFailed(AppPushClient.Failure.refused(" "), in: Self.backend)
            == "The test didn't arrive. The app's push plugin refused without saying why.")
    }

    // MARK: A widget's answer that couldn't go (§13.3)

    @Test func aWidgetAnswerThatStayedHereSaysWhyNotAlwaysOffline() {
        #expect(Problem.widgetNotSent(nil, botMode: true, in: Self.backend) == "Not sent. Bot Mode isn't connected right now.")
        #expect(Problem.widgetNotSent(nil, botMode: false, in: Self.gateway) == "Not sent. Studio isn't connected right now.")
        let offline = Problem.of(Self.offline, in: Self.gateway)
        #expect(Problem.widgetNotSent(offline, botMode: false, in: Self.gateway) == "Not sent. This iPhone is offline.")
    }
}
