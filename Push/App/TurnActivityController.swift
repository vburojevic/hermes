#if os(iOS)
import ActivityKit
import HermesKit
import HermesPush
import UIKit

/// The Live Activity for a long turn (`docs/notifications.md` §4): one per gateway (the newest
/// running turn wins) once a turn has run 15 s. ActivityKit only starts activities for an app in
/// front ("Requester is not foreground"), so it starts while the app is still showing — when the
/// turn passes 15 s, or as the person leaves — not after it's gone. Its push token goes to the
/// gateway's plugin, which sends the updates; the app ends it with the result, dismissed after
/// 4 minutes.
@MainActor
final class TurnActivityController {
    struct Running {
        weak var conversation: ConversationModel?
        var gatewayID: UUID
        var startedAt: Date
    }

    private unowned let center: PushCenter
    /// Turns running now, by conversation.
    private var running: [ObjectIdentifier: Running] = [:]
    private var tokenTasks: [String: Task<Void, Never>] = [:]
    /// How the newest approval on each gateway's activity is answered (from the plugin's state).
    private var routes: [UUID: PushNotice.Answer] = [:]
    private var pendingStart: Task<Void, Never>?
    private var isBackground = false

    init(center: PushCenter) {
        self.center = center
    }

    private var enabled: Bool {
        center.preferences.liveActivity && ActivityAuthorizationInfo().areActivitiesEnabled && center.deviceToken != nil
    }

    // MARK: Turns

    func turnStarted(in conversation: ConversationModel, gatewayID: UUID, at date: Date) {
        running[ObjectIdentifier(conversation)] = Running(conversation: conversation, gatewayID: gatewayID, startedAt: date)
        scheduleStart()
    }

    func turnFinished(in conversation: ConversationModel, ok: Bool, result: String?) {
        guard running.removeValue(forKey: ObjectIdentifier(conversation)) != nil, let session = conversation.sessionID else { return }
        for activity in Activity<TurnActivityAttributes>.activities where activity.attributes.sessionID == session {
            let current = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))
            var state = TurnActivityState(phase: .done, startedAt: current.startedAt, title: current.title, result: result, ok: ok)
            state.endedAt = .now
            let id = activity.id
            Task { await Self.end(id, with: state, dismissal: .after(.now.addingTimeInterval(240))) }
            forget(activity)
        }
    }

    func requestsResolved(_ ids: Set<String>) {
        requestsResolved(Array(ids))
    }

    /// An approval on the activity was answered: back to working until the gateway says more.
    func requestsResolved(_ ids: [String]) {
        for activity in Activity<TurnActivityAttributes>.activities {
            let state = activity.content.state.state(keys: center.shared.keys(for: activity.attributes.gatewayID), token: center.shared.activityToken(creating: false))
            guard state.phase == .needsYou, let request = state.requestID, ids.contains(request) else { continue }
            var next = state
            next.phase = .working
            next.command = nil
            next.question = nil
            next.requestID = nil
            next.step = String(localized: "Continuing")
            let id = activity.id
            Task { await Self.update(id, to: next) }
        }
    }

    func answerRoute(gatewayID: UUID) -> PushNotice.Answer? {
        let state = Activity<TurnActivityAttributes>.activities.first { $0.attributes.gatewayID == gatewayID }?
            .content.state.state(keys: center.shared.keys(for: gatewayID), token: center.shared.activityToken(creating: false))
        return state?.answer ?? routes[gatewayID]
    }

    // MARK: App state

    /// Leaving: still in front for a moment, the last chance to start an activity.
    func appWillResignActive() {
        if enabled { _ = startDue() }
    }

    func appDidEnterBackground() {
        isBackground = true
        pendingStart?.cancel()
        pendingStart = nil
    }

    func appDidBecomeActive() {
        isBackground = false
        scheduleStart()
    }

    /// Starts each gateway's activity as its newest turn passes 15 s, while the app is in front.
    private func scheduleStart() {
        guard enabled, pendingStart == nil, !isBackground else { return }
        pendingStart = Task { [weak self] in
            while let self, !Task.isCancelled, !self.isBackground {
                guard let wait = self.startDue() else { break }
                try? await Task.sleep(for: .seconds(max(wait, 0.5)))
            }
            self?.pendingStart = nil
        }
    }

    /// Starts what's due; returns how long until the next one is, if any.
    private func startDue() -> Double? {
        var nextWait: Double?
        let newest = Dictionary(grouping: running.values.filter { $0.conversation?.isWorking == true }, by: \.gatewayID)
            .compactMapValues { $0.max { $0.startedAt < $1.startedAt } }
        for (gatewayID, turn) in newest {
            let elapsed = Date.now.timeIntervalSince(turn.startedAt)
            guard elapsed >= 15 else {
                nextWait = min(nextWait ?? .infinity, 15 - elapsed)
                continue
            }
            guard let conversation = turn.conversation, let session = conversation.sessionID else { continue }
            let existing = Activity<TurnActivityAttributes>.activities.filter { $0.attributes.gatewayID == gatewayID }
            if existing.contains(where: { $0.attributes.sessionID == session && $0.activityState == .active }) { continue }
            for old in existing {
                let id = old.id
                Task { await Self.end(id, with: nil, dismissal: .immediate) }
                forget(old)
            }
            start(conversation, session: session, gatewayID: gatewayID, startedAt: turn.startedAt)
        }
        return nextWait
    }

    private func start(_ conversation: ConversationModel, session: String, gatewayID: UUID, startedAt: Date) {
        guard let workspace = center.model?.workspaces[gatewayID] else { return }
        let title = center.chatTitle(of: conversation, in: workspace)
        // A Bot's own face works in the Island (a photo Bot keeps the wing).
        var face: FaceLook?
        if let roster = workspace.roster, let name = conversation.botName, let bot = roster.bot(named: name) {
            let appearance = roster.appearance(for: bot)
            if appearance.imageURL == nil { face = appearance.look }
        }
        let attributes = TurnActivityAttributes(
            gatewayID: gatewayID, gatewayName: workspace.bot.name, sessionID: session, chatTitle: title, bot: conversation.botName, face: face
        )
        let state = TurnActivityState(
            phase: conversation.pendingApproval == nil ? .working : .needsYou,
            // The same words as the chat's row and pill (`ActivityLine`, `docs/inbox.md` §2); the
            // gateway's pushes carry it on from there.
            step: LiveActivity.line(for: conversation)?.text ?? conversation.liveStatus ?? String(localized: "Working"), startedAt: startedAt, title: title,
            command: conversation.pendingApproval?.command,
            // A flagged command or a card fill is answered in the app, on its card, never from the
            // Lock Screen.
            requestID: conversation.pendingApproval.flatMap { $0.smartDenied || $0.isPaymentFill ? nil : $0.requestID }
        )
        do {
            let activity = try Activity.request(
                attributes: attributes, content: .init(state: .init(state, token: Self.token), staleDate: .now.addingTimeInterval(900), relevanceScore: 50),
                pushType: .token
            )
            observeToken(of: activity, workspace: workspace, session: session)
        } catch {
            center.recordActivityError(Self.refusal(error), error)
        }
    }

    /// The short cause Settings shows for a Live Activity that didn't start (`docs/errors.md`
    /// §13.1 `push.liveActivities`).
    private static func refusal(_ error: any Error) -> Problem.ActivityRefusal {
        switch error as? ActivityAuthorizationError {
        case .denied?: .off
        case .globalMaximumExceeded?, .targetMaximumExceeded?: .tooMany
        case .visibility?: .inBackground
        default: .other
        }
    }

    /// Hands the activity's push token to the gateway, which then sends its updates through the relay.
    private func observeToken(of activity: Activity<TurnActivityAttributes>, workspace: BotWorkspace, session: String) {
        let deviceID = center.shared.deviceID
        let activityID = activity.id
        tokenTasks[activityID] = Task { [weak workspace] in
            for await data in activity.pushTokenUpdates {
                let token = data.map { String(format: "%02x", $0) }.joined()
                guard let workspace else { return }
                do {
                    _ = try await PushResponder.withSocket(workspace) { request in
                        try await request("command.dispatch", [
                            "name": .string("app-push"),
                            "arg": .string("activity " + Self.json([
                                "device_id": deviceID, "token": token, "session_id": session, "activity_id": activityID,
                            ])),
                        ])
                    }
                } catch {
                    // The activity still updates while Hermes runs; only updates from the gateway
                    // while it's away stop until the next token (`docs/errors.md` §15.5).
                    PushCenter.logQuiet("Live Activity token", error)
                }
            }
        }
    }

    private func forget(_ activity: Activity<TurnActivityAttributes>) {
        tokenTasks.removeValue(forKey: activity.id)?.cancel()
        guard let workspace = center.model?.workspaces[activity.attributes.gatewayID] else { return }
        let deviceID = center.shared.deviceID
        Task {
            do {
                _ = try await PushResponder.withSocket(workspace) { request in
                    try await request("command.dispatch", [
                        "name": .string("app-push"), "arg": .string("activity " + Self.json(["device_id": deviceID])),
                    ])
                }
            } catch {
                // The gateway's updates for an ended activity go nowhere: iOS drops them.
                PushCenter.logQuiet("Live Activity end", error)
            }
        }
    }

    // Activities aren't Sendable: tasks look them up by id instead of carrying them.
    nonisolated private static func activity(_ id: String) -> Activity<TurnActivityAttributes>? {
        Activity<TurnActivityAttributes>.activities.first { $0.id == id }
    }

    nonisolated private static func end(_ id: String, with state: TurnActivityState?, dismissal: ActivityUIDismissalPolicy) async {
        await activity(id)?.end(state.map { .init(state: .init($0, token: token), staleDate: nil) }, dismissalPolicy: dismissal)
    }

    nonisolated private static func update(_ id: String, to state: TurnActivityState) async {
        await activity(id)?.update(.init(state: .init(state, token: token), staleDate: nil))
    }

    /// Marks the states this app writes, so the widget never believes a `local` one from a push.
    nonisolated private static var token: String? { PushShared.current.activityToken(creating: true) }

    private static func json(_ values: [String: String]) -> String {
        // Encoding a dictionary of strings can't fail; the empty object is only the compiler's due.
        (try? String(data: JSONEncoder().encode(values), encoding: .utf8)) ?? "{}"
    }
}
#endif
