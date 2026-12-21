import HermesKit
import HermesPush
import UserNotifications
#if os(iOS)
import UIKit
#endif

/// Answers from a notification without opening the app (`docs/notifications.md` §3): Allow Once and
/// Deny, a question's choice or typed answer, and Reply…. The app wakes in the background, opens a
/// fresh connection to that gateway and answers; only a failure leaves a (quiet) notification.
enum PushResponder {
    /// What the person did, copied out of `UNNotificationResponse` (which isn't Sendable).
    struct Response: Sendable {
        var action: String
        var text: String?
        var identifier: String
        var notice: PushNotice?
        /// A local (Mac) notification: its gateway, as the app's id.
        var localGateway: UUID?
        /// What the notification said: the kind-only fallback ("Open Hermes to answer.") when the
        /// service extension never filled in the command.
        var shownBody: String

        nonisolated init(_ response: UNNotificationResponse) {
            action = response.actionIdentifier
            text = (response as? UNTextInputNotificationResponse)?.userText
            identifier = response.notification.request.identifier
            shownBody = response.notification.request.content.body
            let info = response.notification.request.content.userInfo
            notice = NotificationDelegate.notice(from: response.notification)
            localGateway = (info[PushUserInfo.localGateway] as? String).flatMap(UUID.init(uuidString:))
        }

        #if DEBUG
        /// What a tap on one of `notice`'s actions copies out (`-HERMES_PUSH_OPEN answer:`).
        init(action: String, notice: PushNotice, shownBody: String) {
            self.action = action
            self.identifier = notice.id
            self.notice = notice
            self.shownBody = shownBody
        }
        #endif
    }

    enum Failure: Error {
        case unknownGateway, noBackend, expired
        /// A card fill or a flagged command: answered on its card in the app only.
        case answerInApp
        /// The turn that asked is over or moved on (`stale_generation`): Hermes stopped waiting.
        case stoppedWaiting
        /// Hermes refused the answer for another reason, in its words.
        case refused(String)
        /// The answer never left this device, so nothing was answered (`docs/errors.md` §13.2).
        case notSent
    }

    /// The bodies the plugin sends before the service extension fills in the notice (the relay
    /// allows only these), so seeing one means the person never saw the command.
    nonisolated static let fallbackBodies: Set<String> = ["Open Hermes to answer.", "Open Hermes to see it."]

    @MainActor
    static func handle(_ response: Response, center: PushCenter) async {
        #if os(macOS)
        if response.localGateway != nil {
            MacNotifier.shared.handle(response)
            return
        }
        #endif
        guard let notice = response.notice else { return }
        let action = response.action
        switch action {
        case UNNotificationDismissActionIdentifier:
            return
        case NotificationCatalog.Action.allowOnce, NotificationCatalog.Action.deny,
             NotificationCatalog.Action.memorySave, NotificationCatalog.Action.memoryDontSave:
            let allows = action == NotificationCatalog.Action.allowOnce || action == NotificationCatalog.Action.memorySave
            // Allow goes only to what the notification showed: never a command Hermes's safety check
            // flagged or a card fill, never one shown as the bare fallback (the extension didn't
            // run). Those open the chat, where the card shows it whole (and asks for Face ID).
            if allows, notice.smartDenied || notice.isPaymentFill || Self.fallbackBodies.contains(response.shownBody)
                || !showed(notice, body: response.shownBody, center: center) {
                center.open(notice)
                return
            }
            await answer(notice, center: center, identifier: response.identifier) {
                try await approve(notice, choice: allows ? .once : .deny, center: center)
            }
        case NotificationCatalog.Action.reply:
            let text = response.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !text.isEmpty else { return }
            await answer(notice, center: center, identifier: response.identifier) {
                if notice.kind == .question {
                    try await answerQuestion(notice, with: text, center: center)
                } else if notice.kind == .cardNeedsYou {
                    try await answerCard(notice, with: text, center: center)
                } else {
                    try await reply(notice, with: text, center: center)
                }
            }
        default:
            if let index = NotificationCatalog.Action.choiceIndex(action), notice.actionChoices.indices.contains(index) {
                await answer(notice, center: center, identifier: response.identifier) {
                    try await answerQuestion(notice, with: notice.actionChoices[index], center: center)
                }
            } else {
                // A tap, More Options…, or Open: the chat with its card docked.
                center.open(notice)
            }
        }
    }

    /// Whether the notification said what this device makes of the notice: when the service
    /// extension didn't run, the text on screen is the relay's, which could name another command
    /// than the one the envelope holds.
    @MainActor
    static func showed(_ notice: PushNotice, body: String, center: PushCenter) -> Bool {
        guard notice.kind == .approval else { return true }
        let gateway = center.shared.gateway(notice.gateway?.id)
        let presentation = NoticePresentation(notice, gatewayName: gateway?.name, slot: gateway?.slot,
                                              showDetails: center.shared.preferences.showDetails)
        return presentation.body == body
    }

    /// Runs one answer, keeping the app alive for it, and says so only if it failed.
    @MainActor
    private static func answer(_ notice: PushNotice, center: PushCenter, identifier: String, _ work: @escaping @MainActor () async throws -> Void) async {
        // Background time for it, given back before it runs out even if reconnecting takes long.
        let activity = BackgroundActivity()
        activity.begin("Hermes answer")
        defer { activity.end() }
        do {
            try await work()
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            if let request = notice.requestID { await center.removeDelivered(requests: [request]) }
            await center.refreshBadge()
        } catch {
            await reportFailure(notice, error: error, center: center)
        }
    }

    // MARK: - Approvals

    @MainActor
    static func approve(_ notice: PushNotice, choice: ApprovalChoice, center: PushCenter) async throws {
        guard let requestID = notice.requestID else { throw Failure.expired }
        if notice.isExpired() { throw Failure.expired }
        let (workspace, apiKey) = try gateway(for: notice, center: center)
        if notice.answer?.via == "run", let runID = notice.answer?.runID {
            // An API server run: its approval queue lives in the gateway process.
            guard let apiKey else { throw Failure.unknownGateway }
            let client = HermesClient(baseURL: workspace.bot.baseURL, apiKey: apiKey)
            let answer = RunPromptAnswer(kind: .approval, requestID: requestID, value: choice.rawValue, generation: nil)
            if try await client.answer(answer, runID: runID) == .notPending { throw Failure.expired }
            return
        }
        let session = notice.answer?.sessionID ?? notice.chatID ?? ""
        _ = try await withSocket(workspace) { request in
            // The session's snapshot says how the approval was asked, so it's answered in that shape:
            // Hermes Agent 0.23 lists its prompts and takes only their own call, and its answer
            // counts only from a socket that resumed the session. An older gateway that can't
            // resume it still takes the answer by request id, as it always has.
            let snapshot: JSONValue?
            do {
                snapshot = try await request("session.resume", resumeParams(notice, session: session))
            } catch let refusal as GatewayRPCError where refusal.refusalReason == nil {
                snapshot = nil
            }
            try await send(.approval(requestID: requestID, choice: choice, sessionID: session, snapshot: snapshot, profile: notice.profile), request)
            return .null
        }
    }

    /// What an Allow from the Live Activity would answer, read back from Hermes: the activity names
    /// only a request id, and whatever pushed it isn't trusted to say which command that is. A card
    /// fill or a flagged command is refused here (it's answered on its card), as is one Hermes no
    /// longer lists.
    @MainActor
    static func checkActivityApproval(_ notice: PushNotice, center: PushCenter) async throws {
        guard let requestID = notice.requestID else { throw Failure.expired }
        let (workspace, apiKey) = try gateway(for: notice, center: center)
        if notice.answer?.via == "run", let runID = notice.answer?.runID {
            guard let apiKey else { throw Failure.unknownGateway }
            let approval = try await HermesClient(baseURL: workspace.bot.baseURL, apiKey: apiKey).runStatus(runID: runID).approval
            guard let approval, approval.requestID == requestID || approval.gatewayRequestID == requestID else { throw Failure.expired }
            if approval.smartDenied || approval.isPaymentFill { throw Failure.answerInApp }
            return
        }
        let session = notice.answer?.sessionID ?? notice.chatID ?? ""
        let snapshot = try await withSocket(workspace) { request in
            try await request("session.resume", resumeParams(notice, session: session))
        }
        switch NotificationAnswer.check(requestID: requestID, snapshot: snapshot) {
        case .allowed: return
        case .answerInApp: throw Failure.answerInApp
        case .gone: throw Failure.expired
        }
    }

    // MARK: - Questions

    /// A `clarify` answer: the question is found through the session's resume snapshot (the
    /// plugin's request id is the human-input id, not the question's), then answered in the shape
    /// it was asked: `clarify.respond` on Hermes Agent 0.23, `request.answer` before it.
    @MainActor
    static func answerQuestion(_ notice: PushNotice, with text: String, center: PushCenter) async throws {
        if notice.isExpired() { throw Failure.expired }
        let (workspace, _) = try gateway(for: notice, center: center)
        let session = notice.answer?.sessionID ?? notice.chatID ?? ""
        _ = try await withSocket(workspace) { request in
            let snapshot = try await request("session.resume", resumeParams(notice, session: session))
            let wanted = notice.questions.first?.question ?? notice.body
            try await send(.question(wanted: wanted, answer: text, sessionID: session, snapshot: snapshot, profile: notice.profile), request)
            return .null
        }
    }

    /// `session.resume` for the notice's chat, in the profile it ran in.
    private static func resumeParams(_ notice: PushNotice, session: String) -> [String: JSONValue] {
        var resume: [String: JSONValue] = ["session_id": .string(session), "omit_messages": .bool(true)]
        if let profile = notice.profile { resume["profile"] = .string(profile) }
        return resume
    }

    /// Sends the answer and throws unless Hermes took it. A prompt's refusal says why
    /// (`SessionPrompts.outcome(error:)`); anything else that went wrong reads as not reaching it.
    @MainActor
    private static func send(_ answer: NotificationAnswer, _ request: Request) async throws {
        let outcome: SessionPromptOutcome
        switch answer {
        case .gone:
            outcome = .answeredElsewhere
        case .request(let method, let params):
            outcome = answer.outcome(result: try await request(method, params))
        case .prompt(let call):
            do {
                outcome = answer.outcome(result: try await request(call.method, call.params))
            } catch {
                let refusal = SessionPrompts.outcome(error: error)
                if refusal == .notSent { throw error }
                outcome = refusal
            }
        }
        switch outcome {
        case .resolved: return
        case .answeredElsewhere: throw Failure.expired
        case .stoppedWaiting, .notWaiting: throw Failure.stoppedWaiting
        case .refused(let words): throw Failure.refused(words)
        case .notSent: throw Failure.notSent
        }
    }

    // MARK: - Replies

    /// Reply… on a card that needs you: the answer goes on the card as a comment, then the card
    /// goes back to Ready for the dispatcher to pick up (`docs/board.md` §3).
    @MainActor
    static func answerCard(_ notice: PushNotice, with text: String, center: PushCenter) async throws {
        let (workspace, _) = try gateway(for: notice, center: center)
        guard let card = notice.cardID, let client = workspace.roster?.boardClient else { throw Failure.noBackend }
        let board = notice.board ?? "default"
        try await client.commentOnBoardCard(card, board: board, body: text)
        try await client.updateBoardCard(card, board: board, column: "ready")
    }

    /// The Bot profile a reply is sent in through Bot Mode, or nil for the gateway's own chat: a
    /// Bot's own chat or another of its chats, and with no key on this device a chat with a Bot's
    /// profile, since Bot Mode is the only way left to answer it.
    @MainActor
    private static func botProfile(answering notice: PushNotice, in workspace: BotWorkspace, hasKey: Bool, center: PushCenter) -> String? {
        switch center.routing(in: workspace).destination(for: notice) {
        case .bot(let profile)?, .botChat(let profile, _)?:
            return profile
        default:
            guard !hasKey, let profile = notice.profile,
                  workspace.roster?.profiles.contains(where: { $0.name == profile }) == true else { return nil }
            return profile
        }
    }

    /// Reply…: a new message in that chat (or room). The turn runs on the gateway; the reply
    /// notifies like any other. Where it goes is decided by the chat, as a tap is (`NoticeRouting`,
    /// `docs/notifications.md` §3): a Bot's own chat or another of its chats is answered in the
    /// Bot's profile on the backend, any other chat as a run on the gateway, as the app sends there,
    /// even when the notice carries the profile the gateway runs under.
    @MainActor
    static func reply(_ notice: PushNotice, with text: String, center: PushCenter) async throws {
        let (workspace, apiKey) = try gateway(for: notice, center: center)
        if let room = notice.roomID {
            _ = try await withSocket(workspace) { request in
                try await request("groups.send", [
                    "room_id": .string(room), "event_id": .string(UUID().uuidString),
                    "payload": .object(["text": .string(text), "thread_id": .string("main")]),
                ])
            }
            return
        }
        guard let chat = notice.chatID else { throw Failure.unknownGateway }
        if let profile = botProfile(answering: notice, in: workspace, hasKey: apiKey != nil, center: center) {
            // A Bot Chat or another of a Bot's chats: its session lives in the Bot's profile, on the backend.
            _ = try await withSocket(workspace, submitting: { request, submit in
                func resume() async throws -> String {
                    let resumed = try await request("session.resume", [
                        "session_id": .string(chat), "profile": .string(profile), "omit_messages": .bool(true),
                    ])
                    guard let runtime = resumed["session_id"]?.stringValue else { throw Failure.expired }
                    return runtime
                }
                // One id for the reply, so a resend after a stale session is the same message.
                let reply = PromptSubmitContract(sessionID: try await resume(), text: text, queued: false, profile: profile)
                return try await PromptSubmitContract.submittingOnce(reply, send: submit, resume: resume)
            })
            if let roster = workspace.roster { ShareSuggestions.sent(toBot: profile, in: roster) }
            return
        }
        guard let apiKey else { throw Failure.unknownGateway }
        let client = HermesClient(baseURL: workspace.bot.baseURL, apiKey: apiKey)
        _ = try await client.startRun(
            sessionID: chat, input: text, model: nil, reasoningEffort: nil, idempotencyKey: UUID().uuidString
        )
        ShareSuggestions.sent(toGateway: workspace)
    }

    // MARK: - Connections

    @MainActor
    private static func gateway(for notice: PushNotice, center: PushCenter) throws -> (BotWorkspace, String?) {
        guard let model = center.model,
              let appID = center.shared.gateway(notice.gateway?.id)?.appID,
              let workspace = model.workspaces[appID]
        else { throw Failure.unknownGateway }
        return (workspace, model.apiKey(for: workspace.bot))
    }

    typealias Request = (_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue
    /// `prompt.submit` with the params the socket carrying it takes (`PromptSubmitContract`).
    typealias Submit = (_ submit: PromptSubmitContract) async throws -> JSONValue

    /// The gateway's backend socket: the live one if it's up, else a fresh one just for this.
    @MainActor
    static func withSocket(_ workspace: BotWorkspace, _ body: (Request) async throws -> JSONValue) async throws -> JSONValue {
        try await withSocket(workspace, submitting: { request, _ in try await body(request) })
    }

    /// `withSocket`, for a body that also sends a message.
    @MainActor
    static func withSocket(
        _ workspace: BotWorkspace,
        submitting body: (@escaping Request, @escaping Submit) async throws -> JSONValue
    ) async throws -> JSONValue {
        guard let roster = workspace.roster else { throw Failure.noBackend }
        if roster.state.isOnline {
            return try await body(
                { method, params in try await roster.request(method, params, timeout: .seconds(20)) },
                { submit in try await roster.submitPrompt(submit, timeout: .seconds(20)) }
            )
        }
        let socket = try await makeSocket(workspace)
        defer { Task { await socket.close() } }
        return try await body(
            { method, params in try await socket.request(method, params, timeout: .seconds(20)) },
            { submit in
                try await socket.request("prompt.submit", submit.params(sessionAuthority: await socket.sessionAuthority), timeout: .seconds(20))
            }
        )
    }

    /// A one-off connection to the gateway's backend with the saved sign-in (a local backend's
    /// token changes on restart, so an automatic sign-in reads it again once).
    @MainActor
    private static func makeSocket(_ workspace: BotWorkspace) async throws -> GatewaySocket {
        guard let link = workspace.bot.backend else { throw Failure.noBackend }
        let client = BackendClient(baseURL: link.url, credential: PushCenter.shared.model?.backendCredential(for: workspace.bot))
        do {
            let socket = GatewaySocket(url: try await client.gatewaySocketURL())
            try await socket.connect()
            return socket
        } catch where link.signIn == .automatic {
            _ = try await client.discoverSessionToken()
            let socket = GatewaySocket(url: try await client.gatewaySocketURL())
            try await socket.connect()
            return socket
        }
    }

    // MARK: - Failure

    /// What went wrong, as a quiet notification (no sound): "Your answer didn't go out" with its
    /// cause ("Studio is offline."), "Studio didn't take your answer" with Hermes's words, or
    /// "Already answered" only when Hermes no longer had it pending (`docs/errors.md` §13.2).
    @MainActor
    static func reportFailure(_ notice: PushNotice, error: any Error, center: PushCenter) async {
        // The gateway's own name when this device knows it; "Hermes" only stands in for the words.
        let known = (center.shared.gateway(notice.gateway?.id)?.name ?? notice.gateway?.name).flatMap { $0.isEmpty ? nil : $0 }
        let name = known ?? "Hermes"
        let content = UNMutableNotificationContent()
        if case Failure.expired? = error as? Failure {
            content.title = String(localized: "Already answered")
            content.body = String(localized: "That request on \(name) was answered elsewhere or timed out.")
        } else if case Failure.answerInApp? = error as? Failure {
            content.title = String(localized: "Answer in Hermes")
            content.body = String(localized: "This one is answered on its card in the chat.")
        } else if case Failure.stoppedWaiting? = error as? Failure {
            content.title = String(localized: "Hermes stopped waiting")
            content.body = String(localized: "The turn on \(name) ended before your answer got there.")
        } else {
            let problem = failureProblem(notice, error: error, gateway: name, known: known != nil, center: center)
            content.title = problem.headline
            content.body = problem.explanation ?? ""
        }
        content.threadIdentifier = notice.thread
        content.categoryIdentifier = NotificationCatalog.Category.open.rawValue
        content.interruptionLevel = .active
        content.userInfo = PushUserInfo.values(for: notice)
        #if DEBUG
        // What the notice said, for checking it where the banner itself can't be captured.
        ConnectionLog.logger.notice(
            "push: answer failed: \(content.title, privacy: .public) | \(content.body, privacy: .public)")
        if (UserDefaults.standard.string(forKey: "HERMES_PUSH_OPEN") ?? "").hasPrefix("answer:") {
            center.debugPosted = .init(title: content.title, body: content.body)
        }
        #endif
        let request = UNNotificationRequest(identifier: "failed-\(notice.id)", content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            let failure = error as NSError
            ConnectionLog.logger.error(
                "push: couldn't post that an answer failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
        }
    }

    /// The §13.2 row for an answer that didn't go through: Hermes's refusal, the answer that
    /// never went out, or the short cause of the error that stopped it.
    @MainActor
    private static func failureProblem(_ notice: PushNotice, error: any Error, gateway: String, known: Bool, center: PushCenter) -> Problem {
        switch error as? Failure {
        case .refused(let words)?:
            return Problem.answerRefused(words, gateway: gateway)
        case .notSent?:
            return Problem.pushAnswerNotSent(gateway: gateway)
        case .unknownGateway?:
            return Problem.answerUnknownGateway(gateway: known ? gateway : nil, device: VoiceSetup.deviceKind)
        case .noBackend?:
            return Problem.answerNoBotMode(gateway: gateway)
        default:
            let workspace = try? self.gateway(for: notice, center: center).0
            let context = workspace?.problemContext(for: error) ?? Problem.Context(name: gateway, device: VoiceSetup.deviceKind)
            return Problem.answerFailed(error, gateway: gateway, needsYou: notice.kind.needsYou, in: context)
        }
    }
}

/// Answers from the Live Activity's buttons (`AnswerFromActivityIntent`).
enum ActivityAnswering {
    @MainActor
    static func answer(gatewayID: UUID?, sessionID: String, requestID: String, allow: Bool) async {
        let center = PushCenter.shared
        guard let gatewayID else {
            // The activity no longer names its gateway: say the answer didn't go out rather than
            // nothing at all (`docs/errors.md` §13.2).
            let notice = PushNotice(kind: .approval, id: requestID, thread: sessionID, sessionID: sessionID, requestID: requestID)
            await PushResponder.reportFailure(notice, error: PushResponder.Failure.unknownGateway, center: center)
            return
        }
        let installation = center.installationID(for: gatewayID) ?? ""
        #if os(iOS)
        let route = (center.activities as? TurnActivityController)?.answerRoute(gatewayID: gatewayID)
        #else
        let route: PushNotice.Answer? = nil
        #endif
        var notice = PushNotice(
            kind: .approval, id: requestID, thread: sessionID, sessionID: sessionID, requestID: requestID,
            gateway: .init(id: installation, name: center.shared.gateways[installation]?.name ?? ""),
            answer: route ?? .init(via: "socket", sessionID: sessionID)
        )
        // A Bot's session is found by its profile; without it Hermes answers `not_found`.
        notice.profile = center.shared.botChats(gateway: gatewayID)[sessionID]
            ?? center.shared.botOtherChats(gateway: gatewayID)[sessionID]
        do {
            // Deny needs no check: it can only stop something.
            if allow { try await PushResponder.checkActivityApproval(notice, center: center) }
            try await PushResponder.approve(notice, choice: allow ? .once : .deny, center: center)
            await center.removeDelivered(requests: [requestID])
            await center.refreshBadge()
            #if os(iOS)
            (center.activities as? TurnActivityController)?.requestsResolved([requestID])
            #endif
        } catch {
            await PushResponder.reportFailure(notice, error: error, center: center)
        }
    }
}

/// Receives notifications while the app runs, and the person's answers.
final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationDelegate()

    /// The notice behind a notification. A push is believed only as far as its envelope opens with
    /// this device's key: the plain copy the service extension stores beside it (`hermes.notice`)
    /// could as well have come from the relay, which must never be able to forge a request the
    /// app then answers on the gateway (security scan F15). The plain copy counts only in a
    /// notification the app posted itself (`isRemote` false: the Mac's own notices).
    nonisolated static func notice(from userInfo: [AnyHashable: Any], isRemote: Bool) -> PushNotice? {
        guard let envelope = PushEnvelope(payload: userInfo[PushUserInfo.envelope]) else {
            return isRemote ? nil : PushUserInfo.notice(in: userInfo)
        }
        return notice(opening: envelope)
    }

    /// The notice inside a push's envelope, opened off the main thread: opening reads the key
    /// from the Keychain and decrypts. For a background push, whose handler can wait for it.
    @concurrent nonisolated static func remoteNotice(opening envelope: PushEnvelope) async -> PushNotice? {
        notice(opening: envelope)
    }

    nonisolated private static func notice(opening envelope: PushEnvelope) -> PushNotice? {
        let shared = PushShared.current
        // Only with the key of the gateway it's from (`PushShared.open`), named as the service
        // extension named it.
        guard let opened = shared.open(envelope) else { return nil }
        var notice = opened.notice
        notice.nameBot(chats: shared.botChats(gateway: opened.gateway.appID), names: shared.botNames(gateway: opened.gateway.appID))
        return notice
    }

    nonisolated static func notice(from notification: UNNotification) -> PushNotice? {
        notice(from: notification.request.content.userInfo, isRemote: notification.request.trigger is UNPushNotificationTrigger)
    }

    /// Answers on the main thread too, like `didReceive` below: the async form answered wherever
    /// the work finished.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let notice = Self.notice(from: notification)
        Task { @MainActor in
            completionHandler(PushCenter.shared.presentation(for: notice))
        }
    }

    /// Finishes on the main thread: UIKit updates the app's snapshot in the completion handler and
    /// stops the app if that runs anywhere else. The `async` form called it wherever the handling
    /// finished, and opening a notice crashed the app (TestFlight 2610152328).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let response = PushResponder.Response(response)
        Task { @MainActor in
            await PushCenter.shared.handle(response)
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?) {
        Task { @MainActor in PushCenter.shared.showSettings = true }
    }
}
