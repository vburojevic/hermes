import Foundation
import HermesKit
import HermesPush
import Observation
import os
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// One gateway's widgets (`docs/widgets.md` §4): the newest revision of each, what this device
/// sent and when, batches waiting to go, and each widget's view state. Answered, locked and
/// folded come from the chat's own rows (`WidgetChatFacts`), so they hold on every device.
@MainActor
@Observable
final class WidgetStore {
    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "widgets")

    /// A failure that shows nowhere, as domain and code: an error's description can carry a URL
    /// or the gateway's words (AGENTS.md, Security and privacy).
    static func logFailure(_ what: String, _ error: any Error) {
        let failure = error as NSError
        logger.notice("widgets: \(what, privacy: .public) failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
    }

    let gatewayID: UUID
    @ObservationIgnored weak var workspace: BotWorkspace?

    /// The gateway has the `hermes-app-widgets` plugin: the `widget` tool is in its tool list
    /// (`docs/widgets.md` §11).
    private(set) var isAvailable = false
    /// The tool list has answered once (`checkSupport`): until then a chat is marked anyway.
    @ObservationIgnored private var supportChecked = false
    /// Why the last check couldn't read the tool list at all, so Setup says it couldn't check
    /// rather than calling the plugin missing (`docs/errors.md` §13.3 `widget.readFailed`).
    private(set) var checkFailure: Problem?

    /// The newest revision read of each widget, by id (stack children included).
    private(set) var results: [String: WidgetReader.Result] = [:]
    /// A tap not in the chat yet, by widget id.
    private(set) var local: [String: WidgetInteraction] = [:]
    /// Answers this device sent, by mid (kept, so a restart still knows which were its own).
    private(set) var mine: Set<String> = []
    /// When this device's answer entered a turn, by mid.
    private(set) var enteredTurn: [String: Date] = [:]
    /// Ticks not sent yet, or sent and not confirmed, by checklist id.
    private(set) var ticks: [String: ChecklistTicks] = [:]
    /// Ratings of a flashcard session in progress, by widget id.
    private(set) var ratings: [String: [(card: String, rating: WidgetAnswer.Rating)]] = [:]
    /// Local interactions (sort, filter, a guide's step…), by widget id: what's saved. Cards read
    /// them through `slots`, so a change redraws only the card it belongs to.
    @ObservationIgnored private var views: [String: WidgetViewState] = [:]
    @ObservationIgnored private var slots: [String: WidgetViewBox] = [:]
    /// A save of `views` waiting for changes to settle.
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var lifecycle: [any NSObjectProtocol] = []
    /// Widgets hidden on this device (the widget menu's Hide).
    private(set) var hidden: Set<String> = []
    /// Widgets pinned to their chats on this gateway (`docs/widgets.md` §4.1): references only,
    /// kept apart from the Inspector's workspace pins. A card is always read from `results`.
    private(set) var pins: [PinnedWidgetRef] = []

    /// Each card's last height, by id, revision and column width: a reopened chat holds the
    /// space until the card draws, so the transcript doesn't jump while scrolling back.
    @ObservationIgnored var heights: [String: Double] = [:]
    @ObservationIgnored private var flushes: [String: Task<Void, Never>] = [:]
    /// Who sends a batch when its timer fires.
    @ObservationIgnored private var batchOwners: [String: WeakConversation] = [:]
    @ObservationIgnored private var loading: Set<String> = []
    /// Widgets a directive names that aren't on this device or in the chat's rows.
    private(set) var missing: Set<String> = []
    /// Why each missing widget couldn't load, for its card (`docs/errors.md` §13.3 `widget.missing`).
    private(set) var missingProblem: [String: Problem] = [:]
    /// Missing widgets the gateway refused to read back: the key or the profile no longer reaches
    /// that chat, so a pin of one says Access removed (`docs/widgets.md` §4.1).
    private(set) var refused: Set<String> = []
    /// Missing widgets the chat's rows were read without: the reply is gone, so a pin of one says
    /// Source missing. A read that failed for any other reason leaves a pin unverified.
    private(set) var notInChat: Set<String> = []
    /// Chats told to the plugin as the app's this run (`docs/widgets.md` §11).
    @ObservationIgnored private var marked: Set<String> = []
    /// Widgets whose payload came from a reply's text (an inline block), not from the plugin.
    @ObservationIgnored private var fromText: Set<String> = []

    init(gatewayID: UUID) {
        self.gatewayID = gatewayID
        mine = WidgetCache.loadMine(gateway: gatewayID)
        pins = WidgetCache.loadPins(gateway: gatewayID)
        // Unsealing the saved view state reads the Keychain: off the main thread, after launch.
        WidgetCache.loadViewsInBackground(gateway: gatewayID) { [weak self] saved in
            Task { @MainActor in self?.restoreViews(saved) }
        }
        // A save still waiting goes before the app leaves the screen or quits.
        #if os(iOS)
        let leaving = [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification]
        let quitting = UIApplication.willTerminateNotification
        #else
        let leaving = [NSApplication.willTerminateNotification]
        let quitting = NSApplication.willTerminateNotification
        #endif
        lifecycle = leaving.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushViews(wait: name == quitting) }
            }
        }
    }

    /// The saved view state is still being read in the background (`restoreViews`).
    @ObservationIgnored private var viewsPending = true
    /// Views forgotten before the saved ones were read, so they don't come back with them.
    @ObservationIgnored private var forgottenEarly: Set<String> = []

    /// What this run changed before the saved view state was read wins over it.
    private func restoreViews(_ saved: [String: WidgetViewState]) {
        guard viewsPending else { return }
        viewsPending = false
        let earlier = views
        let restored = saved.filter { !forgottenEarly.contains($0.key) }.merging(earlier) { _, current in current }
        forgottenEarly = []
        guard restored != earlier else { return }
        views = restored
        for (id, slot) in slots {
            let state = views[id] ?? WidgetViewState()
            if slot.state != state { slot.state = state }
        }
        if !earlier.isEmpty || restored.count != saved.count { saveViewsSoon() }
    }

    // MARK: - Payloads

    func result(_ id: String) -> WidgetReader.Result? {
        results[id]
    }

    func payload(_ id: String) -> WidgetPayload? {
        results[id]?.payload
    }

    /// A payload from a `widget` tool result, a stored row or an inline block (`fromText`). The
    /// newest revision wins and redraws in place; an older one arriving later is dropped. A reply's
    /// text can't rewrite what the plugin wrote, nor the same revision of what text wrote: a Bot's
    /// reply could otherwise swap the terms of another's request under its id, and the person would
    /// sign terms they never saw (security scan F11).
    @discardableResult
    func ingest(_ json: JSONValue, persist: Bool = true, fromText inline: Bool = false) -> WidgetReader.Result? {
        guard let id = json["id"]?.stringValue else { return nil }
        let rev = json["rev"]?.intValue ?? 1
        if let current = results[id], current.rev > rev { return current }
        if let current = results[id], current.rev == rev, current.payload?.json == json { return current }
        if inline, let current = results[id], !fromText.contains(id) || current.rev == rev { return current }
        if inline { fromText.insert(id) } else { fromText.remove(id) }
        let result = WidgetReader.read(json)
        let previous = results[id]?.payload
        missing.remove(id)
        refused.remove(id)
        notInChat.remove(id)
        results[id] = result
        // Widgets inside a stack are widgets of their own: an update to a child replaces just it.
        if case .stack(let stack)? = result.payload?.content {
            for child in stack.children {
                switch child {
                case .payload(let payload) where (results[payload.id]?.rev ?? 0) < payload.rev:
                    results[payload.id] = .ready(payload)
                case .unreadable(let json):
                    if let childID = json["id"]?.stringValue, results[childID] == nil { results[childID] = WidgetReader.read(json) }
                default:
                    break
                }
            }
        }
        if let previous, previous.rev < rev { revisionArrived(id, from: previous, to: result.payload) }
        if let payload = result.payload { reconcilePins(with: payload) }
        if persist { WidgetCache.save(json, result: result, gateway: gatewayID) }
        return result
    }

    /// The payloads in a chat's stored rows (`docs/widgets.md` §2).
    func ingest(messages: [SessionMessage]) {
        for message in messages where message.role == "tool" && message.toolName == WidgetToolResult.widgetTool {
            if let json = WidgetToolResult.payload(fromText: message.content.text) { ingest(json) }
        }
    }

    /// A widget a directive names but this device hasn't read: the payloads kept on the device,
    /// then the chat's rows again with the ones compression set aside.
    func loadMissing(_ id: String, conversation: ConversationModel?) {
        guard results[id] == nil, !missing.contains(id), loading.insert(id).inserted else { return }
        Task {
            defer { loading.remove(id) }
            if let json = await WidgetCache.load(id, gateway: gatewayID) {
                ingest(json, persist: false)
                return
            }
            let failure = await conversation?.fetchWidgetRows(limit: 200)
            if results[id] == nil, missing.insert(id).inserted {
                missingProblem[id] = .widgetMissing(failure, in: conversation?.problemContext(.gateway) ?? Problem.Context(name: workspace?.bot.name))
                if Self.isRefusal(failure) { refused.insert(id) }
                if failure == nil, conversation?.sessionID != nil { notInChat.insert(id) }
                // The id alone: a directive's alt is the agent's words and stays out of logs.
                WidgetStore.logger.notice("widgets: no stored widget for directive \(id, privacy: .public)")
            }
        }
    }

    /// Try Again on "Couldn't load this widget": the chat's rows once more.
    func retryMissing(_ id: String, conversation: ConversationModel?) {
        missing.remove(id)
        missingProblem[id] = nil
        refused.remove(id)
        notInChat.remove(id)
        loadMissing(id, conversation: conversation)
    }

    /// Retry on a pin: the chat's rows read again even when this device holds the widget, so a
    /// newer revision, a refusal or a lost reply shows (`docs/widgets.md` §4.1).
    func recheckPin(_ id: String, conversation: ConversationModel?) {
        guard results[id] != nil else {
            retryMissing(id, conversation: conversation)
            return
        }
        guard let conversation, loading.insert(id).inserted else { return }
        Task {
            defer { loading.remove(id) }
            let failure = await conversation.fetchWidgetRows(limit: 200)
            if Self.isRefusal(failure) {
                refused.insert(id)
            } else if failure == nil {
                refused.remove(id)
            }
        }
    }

    private static func isRefusal(_ error: (any Error)?) -> Bool {
        switch error as? HermesError {
        case .unauthorized?, .accessRefused?: true
        case .server(let status, _, _)?: status == 403
        default: false
        }
    }

    private func revisionArrived(_ id: String, from previous: WidgetPayload, to payload: WidgetPayload?) {
        // A newer revision settles what was waiting on the older one.
        local[id] = nil
        unsent[id] = nil
        if let ticks = ticks[id], case .checklist(let old) = previous.content, case .checklist(let new)? = payload?.content {
            let rebased = ticks.rebased(from: old, to: new, rev: payload?.rev ?? previous.rev)
            self.ticks[id] = rebased.unsent.isEmpty ? nil : rebased
        }
        if payload?.envelope.resolution != nil { ratings[id] = nil }
    }

    // MARK: - Chat pins (`docs/widgets.md` §4.1)

    /// The pins of one chat, in the order they were pinned.
    func pins(profileID: String?, chatID: String) -> [PinnedWidgetRef] {
        pins.scoped(gatewayID: gatewayID, profileID: profileID, chatID: chatID)
    }

    /// The pin of a widget in a chat, if it has one.
    func pin(for widgetID: String, profileID: String?, chatID: String) -> PinnedWidgetRef? {
        pins(profileID: profileID, chatID: chatID).first { $0.widgetID == widgetID }
    }

    /// Pins (or re-pins) a widget to its chat. A widget can be pinned once per chat: pinning it
    /// from another turn moves the pin there.
    func pin(_ ref: PinnedWidgetRef) {
        guard ref.gatewayID == gatewayID else { return }
        pins = pins.filter { !($0.matchesScope(gatewayID: gatewayID, profileID: ref.profileID, chatID: ref.chatID) && $0.widgetID == ref.widgetID) }
            .pinning(ref)
        WidgetCache.savePins(pins, gateway: gatewayID)
    }

    func unpin(_ key: PinnedWidgetRef.Key) {
        let kept = pins.unpinning(key)
        guard kept.count != pins.count else { return }
        pins = kept
        WidgetCache.savePins(pins, gateway: gatewayID)
    }

    /// A chat that's gone takes its pins with it.
    func purgePins(profileID: String?, chatID: String) {
        let kept = pins.purging(gatewayID: gatewayID, profileID: profileID, chatID: chatID)
        guard kept.count != pins.count else { return }
        pins = kept
        WidgetCache.savePins(pins, gateway: gatewayID)
    }

    /// What a pin shows now: `nil` while its widget is still being read on this device. Read from
    /// the store and the connection, never by running a tool again; an expired, private or
    /// offline widget never shows its last payload as live.
    func pinState(_ ref: PinnedWidgetRef, isOnline: Bool, sourceExists: Bool?, now: Date = .now) -> PinnedWidgetState? {
        let id = ref.widgetID
        let payload = payload(id)
        if payload == nil, isOnline, !missing.contains(id) { return nil }
        // A read that failed in transit says nothing about the reply: the pin stays unverified,
        // as offline, until Retry reads the chat again.
        let unverified = payload == nil && !notInChat.contains(id) && !refused.contains(id)
        let check = PinnedWidgetCheck.from(
            payload: payload, hasAccess: !refused.contains(id), isOnline: isOnline && !unverified,
            sourceExists: isOnline && notInChat.contains(id) ? false : sourceExists, now: now
        )
        return ref.evaluateState(check)
    }

    /// A newer revision of a pinned widget: the pin learns it (and its privacy and expiry), so
    /// the Pins tab says Updated. The revision it was pinned at stays.
    private func reconcilePins(with payload: WidgetPayload) {
        guard pins.contains(where: { $0.widgetID == payload.id }) else { return }
        let now = Date.now
        let reconciled = pins.map { $0.widgetID == payload.id ? $0.reconciling(with: payload, checkedAt: now) : $0 }
        guard reconciled != pins else { return }
        pins = reconciled
        WidgetCache.savePins(pins, gateway: gatewayID)
    }

    // MARK: - Support

    /// Looks for the `widget` tool in the gateway's tool list. Only a list that answered can say
    /// the plugin is missing; when neither read answered, `checkFailure` says why.
    func checkSupport(client: HermesClient?, roster: BotRoster?) async {
        var found = false
        var answered = false
        var failure: (any Error)?
        if let client {
            do {
                let toolsets = try await client.toolsets()
                answered = true
                found = toolsets.contains { $0.enabled != false && ($0.tools ?? []).contains(WidgetToolResult.widgetTool) }
            } catch {
                failure = error
            }
        }
        if !found, let roster, roster.isConnected {
            let connections = ConnectionsClient(profile: workspace?.bot.profileName) { method, params in
                try await roster.request(method, params)
            }
            do {
                let tools = try await connections.toolsetTools()
                answered = true
                found = tools.values.contains { $0.contains(WidgetToolResult.widgetTool) }
            } catch {
                failure = failure ?? error
            }
        }
        if Task.isCancelled { return }
        let unread = found || answered ? nil : failure
        if let unread, let workspace {
            let detail = unread as NSError
            Self.logger.notice("widgets: the tool list didn't read (\(detail.domain, privacy: .public) \(detail.code, privacy: .public))")
            checkFailure = Problem.widgetCheckFailed(unread, bot: workspace.bot.name, in: workspace.problemContext(for: unread))
        } else if checkFailure != nil {
            checkFailure = nil
        }
        // A Bot's own profile can have the plugin when Hermes itself doesn't.
        if !found, workspace?.plugins.survey?.profilesRunning(.widgets).isEmpty == false { found = true }
        supportChecked = true
        if found != isAvailable { isAvailable = found }
        if found {
            await registerKeyIfNeeded()
            markKnownChats()
        }
    }

    // MARK: - Signed answers (`docs/widgets.md` §6)

    @ObservationIgnored var signer: any WidgetAnswerSigning = DeviceWidgetSigner.shared
    /// The key generation this gateway has: a new key goes to it before a signed answer does.
    @ObservationIgnored private var registeredGeneration: Int?
    /// Widgets waiting on Face ID: their buttons stay as they are until it's done.
    private(set) var authorizing: Set<String> = []
    /// Why a widget's answer couldn't be confirmed, by widget id, for the card's alert.
    var authProblem: [String: AuthProblem] = [:]

    struct AuthProblem: Equatable {
        var problem: Problem
        /// The cause, the fix and where else to answer, in the alert's one message.
        var message: String { ([problem.cause] + problem.fix + [problem.fallback]).compactMap(\.self).joined(separator: " ") }
        /// Settings can fix it (`docs/setup.md`).
        var opensSettings: Bool { problem.actions.contains { if case .openSettings = $0 { true } else { false } } }
    }

    /// The plugin's commands that aren't about one chat (the signing key, marking known chats) go
    /// through a profile that runs it: Hermes itself, else a Bot that has it, through that Bot's open
    /// chat, since Hermes runs a command without a session in the profile it was launched in. Its
    /// data is the Hermes root's, so any profile's copy marks for all of them.
    private func pluginClient() -> AppWidgetsClient? {
        guard let roster = workspace?.roster, roster.isConnected else { return nil }
        let open = Set(roster.botConversations.filter { $0.value.runtimeSessionID != nil }.keys)
        let profile = workspace?.plugins.survey?.commandProfile(for: .widgets, open: open)
        let bot = profile == "default" ? nil : profile
        let session = bot.flatMap { roster.botConversations[$0]?.runtimeSessionID }
        return AppWidgetsClient(profile: bot, session: session) { method, params in try await roster.request(method, params) }
    }

    /// Gives the gateway this device's key, once per key (contract §6.3). Without a Secure
    /// Enclave there's no key, and the plugin's check is the app's Face ID alone.
    func registerKeyIfNeeded() async {
        guard isAvailable, registeredGeneration != signer.generation,
              let publicKey = signer.publicKey, let client = pluginClient() else { return }
        let generation = signer.generation
        do {
            try await client.registerKey(deviceID: PushShared.current.deviceID, publicKey: publicKey, name: ConversationModel.widgetDevice)
            registeredGeneration = generation
        } catch {
            // Tried again at the next connect and before the next signed answer, so nothing to
            // show; a key that never lands shows as that answer's refusal (`docs/errors.md` §13.3).
            Self.logFailure("registering the signing key", error)
        }
    }

    /// The gateway is being removed from the app: its plugin forgets this device's key.
    func forgetDevice() {
        // The gateway is going: a view-state save still waiting would bring its folder back.
        pendingSave?.cancel()
        pendingSave = nil
        guard registeredGeneration != nil, let client = pluginClient() else { return }
        let deviceID = PushShared.current.deviceID
        Task {
            do {
                try await client.removeKey(deviceID: deviceID)
            } catch {
                // The gateway is going from this device, so there's nowhere left to say it. The
                // plugin keeps an unused key, which signs nothing without this device.
                WidgetStore.logFailure("forgetting this device's key", error)
            }
        }
    }

    /// An answer that needs Face ID or Touch ID and the device's signature: asked first, signed,
    /// then sent like any other. Offline, it isn't sent at all (approvals don't queue).
    func sendSigned(_ answer: WidgetAnswer, title: String, via conversation: any WidgetAnswerSender) {
        guard conversation.canSendWidgetAnswer else {
            noteNotSent(answer, line: conversation.widgetNotSentLine)
            return
        }
        guard authorizing.insert(answer.widgetID).inserted else { return }
        let reason = String(localized: "Confirm “\(title)”")
        Task {
            defer { authorizing.remove(answer.widgetID) }
            do {
                var signed = answer
                signed.sig = try await signer.authorize(answer, reason: reason)
                if signed.sig != nil { await registerKeyIfNeeded() }
                conversation.sendWidgetAnswer(signed)
            } catch DeviceWidgetSigner.Failure.cancelled {
                // Nothing was sent; the buttons are as they were.
            } catch DeviceWidgetSigner.Failure.refused(let reason) {
                authProblem[answer.widgetID] = AuthProblem(problem: .widgetSigner(reason, passcodePath: DeviceSetup.passcodePath))
            } catch {
                WidgetStore.logFailure("confirming an answer", error)
                authProblem[answer.widgetID] = AuthProblem(problem: .widgetSigner(.failed, passcodePath: DeviceSetup.passcodePath))
            }
        }
    }

    /// Bot Mode's socket is up: what goes through it (the signing key, marking the chats this device
    /// knows) runs now, since the gateway's tool list is usually read before the socket opens.
    func socketConnected() {
        // A gateway that restarted may run a newer plugin.
        pluginMayHaveChanged()
        guard isAvailable else { return }
        Task { [weak self] in
            await self?.registerKeyIfNeeded()
            self?.markKnownChats()
        }
    }

    /// Chats told to the plugin in bulk this run, and the call on its way.
    @ObservationIgnored private var bulkMarked: Set<String> = []
    @ObservationIgnored private var bulkMarking: Task<Void, Never>?

    /// Tells the plugin that every chat this device knows is the app's (`docs/widgets.md` §11), so
    /// widgets reach chats it never opens: a Bot Chat a routine writes to, a chat on another
    /// device. On connect and as the lists move; new ids only, 500 to a call.
    func markKnownChats() {
        guard isAvailable, bulkMarking == nil, let workspace, let client = pluginClient() else { return }
        var seen: Set<String> = []
        let ids = (workspace.sessions.map(\.id) + (workspace.roster?.botChats.keys.sorted() ?? []))
            .filter { !$0.isEmpty && !bulkMarked.contains($0) && !marked.contains($0) && seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        bulkMarking = Task { [weak self] in
            defer { self?.bulkMarking = nil }
            for start in stride(from: 0, to: ids.count, by: 500) {
                let batch = Array(ids[start..<min(start + 500, ids.count)])
                do {
                    try await client.markSessions(batch)
                    self?.bulkMarked.formUnion(batch)
                } catch {
                    // Marked again at the next connect; each chat opened is marked on its own (§11).
                    WidgetStore.logFailure("marking known chats", error)
                    return
                }
            }
        }
    }

    /// Whether a chat of `profile` can be marked: what the plugin survey read of that profile, else
    /// the gateway's tool list. A first message sent before either answered marks its chat anyway, so
    /// it isn't answered in plain text for being early (a gateway without the plugin has no command).
    func reaches(profile: String?) -> Bool {
        if let runs = workspace?.plugins.survey?.runs(.widgets, in: profile ?? "default") { return runs }
        return isAvailable || !supportChecked
    }

    func needsMark(_ sessionID: String) -> Bool {
        !marked.contains(sessionID)
    }

    func noteMarked(_ sessionID: String) {
        marked.insert(sessionID)
    }

    // MARK: - Which app sends a turn (`docs/widgets.md` §11)

    /// How long a send waits for the plugin to file its turn marker before it goes anyway.
    static let announceLimit = 2.0
    /// Profiles whose plugin is older than 1.6.0 or missing, not asked again every turn, and those
    /// told without the rich-media render names (older than 1.7.0).
    @ObservationIgnored private var announcements = ClientAnnouncements()

    /// What this device draws in a chat of `profile`: widgets where the plugin reaches it.
    func renders(profile: String?) -> [ClientApp.Render] {
        ClientApp.alwaysRenders + (reaches(profile: profile) ? [.widgets] : [])
    }

    /// Tells the plugin that this app sends the chat's next turn, just before its `prompt.submit`,
    /// so the marker is filed when the plugin's `pre_llm_call` looks for it. `text` is exactly what
    /// the turn sends. Never holds the send up for long or fails it: past `announceLimit`, or on
    /// any error, the turn goes without it.
    func announceClient(runtime: String, storedID: String, text: String, profile: String?,
                        transport: @escaping AppWidgetsClient.Transport) async {
        guard reaches(profile: profile), announcements.shouldAnnounce(profile: profile) else { return }
        let client = AppWidgetsClient(profile: profile, transport: transport)
        let installed = workspace?.plugins.survey?.version(of: .widgets, in: profile ?? "default")
        let identity = announcements.client(ClientApp.thisDevice(renders: renders(profile: profile)),
                                            profile: profile, pluginVersion: installed)
        let hash = ClientApp.textHash(text)
        do {
            let fellBack = try await AppModel.withDeadline(seconds: Self.announceLimit) {
                try await client.announceClientFallingBack(runtimeID: runtime, storedID: storedID, client: identity, textHash: hash)
            }
            announcements.record(fellBack ? .announcedWithoutRichMedia : .announced, profile: profile)
        } catch {
            let outcome = ClientAnnouncements.outcome(of: error)
            announcements.record(outcome, profile: profile)
            if outcome == .failed, !(error is CancellationError) {
                // The turn goes anyway; `announcements` falls back to plain text (§11).
                Self.logFailure("telling the plugin which app sends the turn", error)
            }
        }
    }

    /// The plugin may be new or newer (installed, updated, the gateway reconnected): profiles that
    /// couldn't be told the client are asked again at their next turn.
    func pluginMayHaveChanged() {
        announcements.forgetUnsupported()
    }

    // MARK: - Sending

    /// Marks a tap: this device sent `answer`, and it waits or goes now.
    func noteSent(_ answer: WidgetAnswer, queued: Bool) {
        mine.insert(answer.mid)
        WidgetCache.saveMine(mine, gateway: gatewayID)
        local[answer.widgetID] = .sending(action: answer.action, queued: queued)
        unsent[answer.widgetID] = nil
    }

    /// An answer that stayed on this device, with why (`docs/errors.md` §13.3 `widget.cantSend`);
    /// Try Again sends the same answer through the card again.
    func noteNotSent(_ answer: WidgetAnswer, line: String) {
        local[answer.widgetID] = .notSent(action: answer.action)
        unsent[answer.widgetID] = Unsent(answer: answer, line: line)
    }

    struct Unsent {
        let answer: WidgetAnswer
        let line: String
    }

    /// The answers the status line offers Try Again for, by widget.
    private(set) var unsent: [String: Unsent] = [:]

    /// A message carrying an answer started a turn: the 60 s timer starts now.
    func noteEnteredTurn(_ text: String) {
        guard let answer = WidgetAnswer.parse(text), !answer.mid.isEmpty else { return }
        enteredTurn[answer.mid] = .now
        if case .sending? = local[answer.widgetID] { local[answer.widgetID] = nil }
    }

    // MARK: - Batches (contract §6.1)

    /// Ticks an item; the batch goes 5 s after the last tick, or when the chat closes.
    func tick(_ item: String, in payload: WidgetPayload, conversation: ConversationModel) {
        var batch = ticks[payload.id] ?? ChecklistTicks(rev: payload.rev)
        batch.toggle(item)
        ticks[payload.id] = batch
        batchOwners[payload.id] = WeakConversation(conversation)
        flushes[payload.id]?.cancel()
        flushes[payload.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.flush(payload.id)
        }
    }

    /// Rates a card; the ratings go as one message when the session ends.
    func rate(_ card: String, _ rating: WidgetAnswer.Rating, in payload: WidgetPayload, total: Int, conversation: ConversationModel) {
        var list = ratings[payload.id] ?? []
        list.removeAll { $0.card == card }
        list.append((card, rating))
        ratings[payload.id] = list
        batchOwners[payload.id] = WeakConversation(conversation)
        if list.count >= total { flush(payload.id) }
    }

    /// Sends what's waiting: one widget's batch, or every batch a chat holds (it closed).
    func flush(_ id: String) {
        flushes[id]?.cancel()
        flushes[id] = nil
        guard let conversation = batchOwners[id]?.conversation, let payload = payload(id) else { return }
        // Offline, batches wait for the gateway (`docs/widgets.md` §5).
        guard conversation.canSendWidgetAnswer else { return }
        switch payload.content {
        case .checklist(let list):
            guard var batch = ticks[id], let answer = batch.takeAnswer(payload, list) else { return }
            ticks[id] = batch
            conversation.sendWidgetAnswer(answer)
        case .flashcard:
            guard let list = ratings[id], !list.isEmpty else { return }
            ratings[id] = []
            conversation.sendWidgetAnswer(.flashcards(payload, ratings: list))
        default:
            break
        }
    }

    func flushAll(for conversation: ConversationModel) {
        for (id, owner) in batchOwners where owner.conversation === conversation { flush(id) }
    }

    /// The gateway is back: batches that waited go now.
    func flushWaiting() {
        for id in batchOwners.keys { flush(id) }
    }

    // MARK: - View state

    func view(_ id: String) -> WidgetViewState {
        slot(id).state
    }

    /// The card's own box: made on first read, so a card drawn before its saved state arrives
    /// still redraws when it does.
    private func slot(_ id: String) -> WidgetViewBox {
        if let slot = slots[id] { return slot }
        let slot = WidgetViewBox(state: views[id] ?? WidgetViewState())
        slots[id] = slot
        return slot
    }

    func updateView(_ id: String, _ change: (inout WidgetViewState) -> Void) {
        var state = views[id] ?? WidgetViewState()
        change(&state)
        guard state != views[id] else { return }
        views[id] = state
        slot(id).state = state
        saveViewsSoon()
    }

    /// A chat's cache was dropped: its widgets' view state goes with it.
    func forgetViews(_ ids: some Sequence<String>) {
        var changed = false
        let ids = Array(ids)
        if viewsPending { forgottenEarly.formUnion(ids) }
        for id in ids where views.removeValue(forKey: id) != nil {
            changed = true
            if let slot = slots[id], slot.state != WidgetViewState() { slot.state = WidgetViewState() }
        }
        if changed { saveViewsSoon() }
    }

    /// Saves the view state once changes stop for a moment: a run of taps writes once. The
    /// encoding and sealing happen on `WidgetCache`'s queue, behind the read of the saved state.
    private func saveViewsSoon() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flushViews(wait: false)
        }
    }

    /// Writes a waiting save now; `wait` holds until it's on disk, for an app about to quit.
    private func flushViews(wait: Bool) {
        guard let pendingSave else { return }
        pendingSave.cancel()
        self.pendingSave = nil
        WidgetCache.saveViews(views, gateway: gatewayID, wait: wait)
    }

    func hide(_ id: String) {
        hidden.insert(id)
    }

    func tearDown() {
        flushViews(wait: false)
        lifecycle.forEach { NotificationCenter.default.removeObserver($0) }
        lifecycle = []
        viewsPending = false
        bulkMarking?.cancel()
        bulkMarking = nil
        flushes.values.forEach { $0.cancel() }
        flushes.removeAll()
    }
}

/// One widget's view state, observed on its own: a tap in one card redraws only that card, not
/// every card of the gateway.
@Observable
final class WidgetViewBox {
    var state: WidgetViewState

    init(state: WidgetViewState) {
        self.state = state
    }
}

/// What a widget shows on this device only, never sent (contract §6.1: local interactions).
struct WidgetViewState: Codable, Hashable, Sendable {
    var showsAll = false
    /// Open sections, nodes or groups.
    var expanded: Set<String> = []
    var sortKey: String?
    var sortAscending = true
    var filter: String?
    /// A log's hidden levels.
    var hiddenLevels: Set<String> = []
    /// A guide's step on screen.
    var step: String?
    /// When each guide timer ends, by step id.
    var timers: [String: Date] = [:]
    /// The person's own weights in `compare`.
    var weights: [String: Int]?
    /// The flashcard on screen, and whether it's turned over.
    var card = 0
    var revealed = false
    /// A question folded as Not Answered, opened again.
    var unfolded = false
    /// A multi-select's ticks and its Other text, before Send.
    var selected: Set<String> = []
    var other = ""
    /// A form's typed values before Send (kept across scrolling and relaunch, never sent until then).
    var draft: [String: JSONValue] = [:]
}

/// A chat a batch belongs to, without keeping it alive.
private struct WeakConversation {
    weak var conversation: ConversationModel?

    init(_ conversation: ConversationModel) {
        self.conversation = conversation
    }
}

extension ClientApp {
    /// This build on this device, for `/app-widgets client`: the app's version and build, the
    /// system's version and the kind of device. Never its name or any identifier.
    static func thisDevice(renders: [Render]) -> ClientApp {
        let info = Bundle.main.infoDictionary
        let device: Device
        #if os(macOS)
        device = .mac
        #else
        device = UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #endif
        return ClientApp(
            version: info?["CFBundleShortVersionString"] as? String ?? "0",
            build: info?["CFBundleVersion"] as? String ?? "0",
            device: device,
            osVersion: osVersion(ProcessInfo.processInfo.operatingSystemVersion),
            renders: renders)
    }
}
