import HermesKit
import Observation
import OSLog

/// Settings → Setup for one gateway (`docs/setup.md` §3): every feature that needs something
/// configured, with its state, worked out from what the gateway and this device report. The
/// checks themselves are `GatewaySetup` (HermesKit); this gathers what they read and makes the
/// fixes the person taps.
@MainActor
@Observable
final class SetupCenter {
    /// What the last check read. Live state (the connection, Bot Mode, the Bots) is laid over it
    /// in `facts`, so the page follows a reconnect without checking again.
    private(set) var reads: Reads
    private(set) var isChecking = false
    /// A fix that didn't take: Hermes's words, for an alert.
    var fixError: String?
    /// An update of Hermes the person started here or with /update, while it runs and once
    /// it's done, with its lines (`docs/setup.md` §4.2a).
    private(set) var updateRun: HermesUpdateRun?
    private(set) var updateLog = ActionLog()
    /// A gateway restart started with /restart, the same way.
    private(set) var restartRun: ActionRunState?
    private(set) var restartLog = ActionLog()
    /// Each kind's current run, and the runs before it as they ended, for the chat cards that
    /// started them.
    private(set) var currentJobs: [GatewayJob.Kind: GatewayJob.Ref] = [:]
    private(set) var pastJobs: [GatewayJob.Ref: GatewayJob] = [:]
    @ObservationIgnored private var jobStarts: [GatewayJob.Kind: Date] = [:]
    /// Runs that restarted Hermes and have read the gateway's priority since (`docs/setup.md`
    /// §4.17): their result says when Hermes's rewritten plist put it at background priority.
    private var priorityReadAfter: Set<GatewayJob.Ref> = []
    /// What the last read before each run found: whether the gateway was at background priority
    /// already, or at full priority for the app to put back.
    @ObservationIgnored private var priorityBefore: [GatewayJob.Ref: GatewaySetupFacts.HostPriority] = [:]
    /// Runs after which the app is putting the gateway back at full priority on this Mac, or has.
    private var priorityRestores: [GatewayJob.Ref: GatewayJob.PriorityRestore] = [:]
    @ObservationIgnored private var priorityRead: Task<Void, Never>?
    /// The Mac's priority notice was put away with Not Now (`docs/setup.md` §4.17).
    private(set) var priorityNoticeDismissed: Bool
    @ObservationIgnored private var priorityCheckedAt: Date?

    @ObservationIgnored private weak var workspace: BotWorkspace?
    private static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "setup")

    struct Reads: Equatable {
        var version: String?
        var update: GatewaySetupFacts.UpdateCheck?
        var config: JSONValue?
        var gatewayRunning: Bool?
        var searchIndexRebuilding = false
        var sessionRelay: SessionRelay?
        var activeAgents = 0
        var providerConfigured: Bool?
        var memory: MemoryStatus?
        var curator: CuratorStatus?
        var groupDriver: Bool?
        var groupsMissing = false
        var board: GatewaySetupFacts.Board?
        var taskProblems: [CronJob] = []
        var hostPriority: GatewaySetupFacts.HostPriority?
        var hostIsThisMac = false
        var vaultSources: [VaultSource]?
        var vaultMissing = false
        var botScreen: BotScreenStatus?
    }

    init(workspace: BotWorkspace) {
        self.workspace = workspace
        reads = Reads()
        priorityNoticeDismissed = UserDefaults.standard.bool(forKey: Self.noticeKey(workspace.bot.id))
    }

    // MARK: State

    var facts: GatewaySetupFacts {
        guard let workspace else { return GatewaySetupFacts(gatewayName: "", gatewayOnline: false, botMode: .notLinked) }
        var facts = GatewaySetupFacts(gatewayName: workspace.bot.name, gatewayOnline: workspace.connection.isOnline, botMode: botMode)
        if case .failed(.unsupportedServer) = workspace.connection { facts.gatewayTooOld = true }
        var connectionVersion: String?
        if case .online(let version) = workspace.connection { connectionVersion = version }
        facts.version = reads.version ?? connectionVersion
        facts.update = reads.update
        facts.hostPriority = reads.hostPriority
        facts.hostIsThisMac = reads.hostIsThisMac
        facts.deliveryProtection = workspace.deliveryProtection
        facts.updateRun = updateRun
        facts.config = reads.config
        facts.gatewayRunning = reads.gatewayRunning
        facts.searchIndexRebuilding = reads.searchIndexRebuilding
        facts.sessionRelay = reads.sessionRelay
        facts.device = .current
        facts.providerConfigured = reads.providerConfigured
        facts.defaultModel = workspace.defaultModelName
        facts.usableProviders = workspace.modelOptions.map { $0.usableProviders.count }
        facts.memory = reads.memory
        facts.curator = reads.curator
        if reads.groupDriver != nil {
            facts.groupDriver = reads.groupDriver
            facts.groupsMissing = reads.groupsMissing
        } else if let groups = workspace.roster?.groupRooms.availability {
            facts.groupDriver = groups.driver
            facts.groupsMissing = groups.hermesMissing
        }
        facts.botCount = workspace.roster?.profiles.count ?? 0
        facts.board = reads.board
        facts.taskProblems = reads.taskProblems
        facts.vaultSources = reads.vaultSources
        facts.vaultMissing = reads.vaultMissing
        facts.inAppBrowserRefusal = workspace.inAppBrowser.refusal
        facts.botScreen = reads.botScreen
        facts.access = workspace.bot.access
        if case .failed(let error) = workspace.connection { facts.accessRefusal = error.accessRefusal }
        if let projects = workspace.projects, projects.hasLoaded, !projects.isAvailable { facts.projectsMissing = true }
        if workspace.roster?.chatsSupport == .unsupported { facts.botChatsMissing = true }
        return facts
    }

    private var botMode: GatewaySetupFacts.BotMode {
        guard let workspace, workspace.bot.backend != nil, let roster = workspace.roster else { return .notLinked }
        // Bot Mode's problem, the one its own views show (`docs/setup.md` §4.1,
        // `docs/errors.md` §7.2): a sign-in, a refusal, the wrong server or no answer.
        if let problem = roster.state.problem { return .stopped(problem) }
        return roster.state.isOnline ? .online : .connecting
    }

    /// Hermes on the gateway, in the order the page lists them.
    var hermesStatuses: [SetupStatus] {
        let facts = facts
        return [
            GatewaySetup.access(facts),
            GatewaySetup.botMode(facts),
            GatewaySetup.relay(facts),
            GatewaySetup.hermes(facts),
            GatewaySetup.priority(facts),
            GatewaySetup.models(facts),
        ].compactMap { $0 }.map(shown)
    }

    /// What Hermes does for you, each needing something on the gateway.
    var featureStatuses: [SetupStatus] {
        let facts = facts
        return [
            GatewaySetup.memory(facts),
            GatewaySetup.passwords(facts),
            GatewaySetup.browser(facts),
            GatewaySetup.search(facts),
            GatewaySetup.checkpoints(facts),
            GatewaySetup.tasks(facts),
            GatewaySetup.projects(facts),
            GatewaySetup.botChats(facts),
            GatewaySetup.board(facts),
            GatewaySetup.groupChats(facts),
            GatewaySetup.botReplies(facts),
            GatewaySetup.botScreen(facts),
            GatewaySetup.skills(facts),
            GatewaySetup.learned(facts),
        ].compactMap { $0 }.map(shown)
    }

    /// The app's plugins and push: what reaches this device.
    var deviceReachStatuses: [SetupStatus] {
        [notificationsStatus, widgetsStatus].map(shown)
    }

    /// Everything on the page, for the Settings row's count.
    var allStatuses: [SetupStatus] {
        hermesStatuses + featureStatuses + deviceReachStatuses + (workspace?.voiceSetup.setupStatuses ?? []) + DeviceSetup.shared.statuses
    }

    /// "2 things to set up", from the same list as the page's rows, so the overview and the
    /// Settings row that opens it read the same count (`docs/setup.md` §3).
    var summary: String { SetupSummary.text(allStatuses, hasChecked: hasChecked) }

    /// Check Again's state: dimmed through the first check, a spinner through a later one.
    var checkPhase: SetupCheckPhase { SetupCheckPhase(hasChecked: hasChecked, isChecking: isChecking) }

    // MARK: Notifications and widgets

    static let notificationsID = "notifications"
    static let widgetsID = "widgets"

    var notificationsStatus: SetupStatus {
        let title = String(localized: "Notifications")
        #if HERMES_PUSH
        let push = PushCenter.shared
        let docs = HermesDocs.page("user-guide/features/plugins")
        if push.isDenied {
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "Notifications are off for Hermes, so it can't reach you when it needs an answer."),
                fix: .openSettings
            )
        }
        if !push.canNotify {
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "Hermes can't notify you yet."),
                fix: SetupFix(title: String(localized: "Turn On Notifications"))
            )
        }
        #if os(iOS)
        let gateway = workspace?.bot.name ?? ""
        switch workspace.flatMap({ push.gatewayStates[$0.id] }) {
        case .on(let relay)?:
            // A relay that's down, or that the plugin didn't report on, never reads as ready
            // (`docs/errors.md` §13.1 push.relay).
            if let problem = Problem.pushRelay(relay, gateway: gateway) {
                return SetupStatus(
                    id: Self.notificationsID, state: relay == .unknown ? .unknown : .limited, title: title,
                    detail: [problem.message, problem.cause].compactMap(\.self).joined(separator: " "),
                    fallback: problem.fallback
                )
            }
            if let partial = pluginGap(.push, title: title, id: Self.notificationsID) { return partial }
            if push.timeSensitive == .disabled {
                // Requests that pause Hermes wait out a Focus (`docs/errors.md` §13.1 push.timeSensitive).
                let problem = Problem.pushTimeSensitive
                return SetupStatus(
                    id: Self.notificationsID, state: .limited, title: title, detail: problem.message,
                    fallback: problem.cause, fix: .openSettings
                )
            }
            return SetupStatus(id: Self.notificationsID, state: .ready, title: title, detail: String(localized: "On for \(gateway)"))
        case .notInstalled?:
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "\(gateway) needs the Hermes app plugin to reach this iPhone when the app is closed."),
                fallback: String(localized: "Hermes reaches you while the app is open."),
                fix: SetupFix(title: String(localized: "Set Up…")),
                steps: [
                    SetupStep(String(localized: "Or on \(gateway):"), command: "hermes plugins install vburojevic/hermes-app-push --enable"),
                    .restartGateway,
                ],
                docs: docs
            )
        case .needsBackend?:
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "Needs Bot Mode, so Hermes can reach the app's plugin."),
                fallback: String(localized: "Hermes reaches you while the app is open."),
                fix: .linkBotMode,
                docs: GatewaySetup.Docs.botMode
            )
        case .needsSignIn?:
            // Bot Mode refused its sign-in: its own fix, never Check Again (`docs/notifications.md` §5).
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "Needs Bot Mode, which needs you to sign in again."),
                fallback: String(localized: "Hermes reaches you while the app is open."),
                fix: SetupFix(title: String(localized: "Edit Sign-In…"), action: .signIn),
                docs: GatewaySetup.Docs.botMode
            )
        case .notRegistered(let reason)?:
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: reason,
                fallback: String(localized: "Hermes reaches you while the app is open.")
            )
        case .stopped?:
            // Set Up on the Notifications page puts this iPhone back on the gateway's list.
            return SetupStatus(
                id: Self.notificationsID, state: .notSetUp, title: title,
                detail: String(localized: "You stopped notifications from \(gateway)."),
                fallback: String(localized: "Hermes reaches you while the app is open."),
                fix: SetupFix(title: String(localized: "Set Up…"))
            )
        case .failed(let problem)?:
            return .unknown(id: Self.notificationsID, title: title, reason: [problem.message, problem.cause].compactMap(\.self).joined(separator: " "))
        case .offline?:
            return .unknown(id: Self.notificationsID, title: title, reason: String(localized: "Can't reach \(gateway) to ask."))
        case .checking?, .unknown?, nil:
            return .checking(id: Self.notificationsID, title: title)
        }
        #else
        return SetupStatus(id: Self.notificationsID, state: .ready, title: title, detail: String(localized: "This Mac notifies you while Hermes is open."))
        #endif
        #else
        return SetupStatus(id: Self.notificationsID, state: .unknown, title: title, detail: String(localized: "This build has no notifications."))
        #endif
    }

    var widgetsStatus: SetupStatus {
        let title = String(localized: "Widgets")
        guard let workspace else { return .checking(id: Self.widgetsID, title: title) }
        if workspace.widgets.isAvailable {
            if let partial = pluginGap(.widgets, title: title, id: Self.widgetsID) { return partial }
            // An answer went with Face ID alone because this device's key couldn't sign
            // (`docs/errors.md` §13.3 `widget.signer`).
            if DeviceWidgetSigner.shared.signsWithoutKey {
                let problem = Problem.widgetUnsigned
                return SetupStatus(
                    id: Self.widgetsID, state: .limited, title: title,
                    detail: ([problem.message, problem.cause] + problem.fix).compactMap(\.self).joined(separator: " "),
                    fallback: problem.fallback)
            }
            return SetupStatus(id: Self.widgetsID, state: .ready, title: title, detail: String(localized: "Hermes can send cards the app draws."))
        }
        guard workspace.connection.isOnline else {
            return .unknown(id: Self.widgetsID, title: title, reason: String(localized: "Can't reach \(workspace.bot.name) to ask."))
        }
        // A tool list that didn't read says so with its cause: only a list that answered without
        // the tool means the plugin is missing (`docs/errors.md` §13.3).
        if let problem = workspace.widgets.checkFailure {
            return .unknown(id: Self.widgetsID, title: title, reason: [problem.message, problem.cause].compactMap(\.self).joined(separator: " "))
        }
        return SetupStatus(
            id: Self.widgetsID, state: .limited, title: title,
            detail: String(localized: "\(workspace.bot.name) doesn't have the Hermes app's widgets plugin."),
            fallback: String(localized: "Hermes sends lists, numbers and choices as text."),
            fix: workspace.roster?.isConnected == true ? SetupFix(title: String(localized: "Install…")) : nil,
            steps: [SetupStep(String(localized: "Or on \(workspace.bot.name):"), command: "hermes plugins install vburojevic/hermes-app-widgets --enable")],
            docs: HermesDocs.page("user-guide/features/plugins")
        )
    }

    /// What's left when a plugin works for the gateway itself but not everywhere: missing or older
    /// in some Bots, turned off, or a restart to finish (`AppPluginStatus`, the plugins page's
    /// words), or a check that failed. Nil when it's current everywhere or Bot Mode can't tell.
    private func pluginGap(_ plugin: AppPlugin, title: String, id: String) -> SetupStatus? {
        guard let model = workspace?.plugins else { return nil }
        let status = model.status(for: plugin)
        switch status {
        case .restartPending:
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: AppPluginsModel.line(for: status, title: model.title(of:)),
                steps: [SetupStep(String(localized: "Restart it from Apps and Tools → Plugins → \(plugin.words.title), or on \(model.gatewayName):"), command: "hermes gateway restart")],
                docs: HermesDocs.page("user-guide/features/plugins")
            )
        case .missing, .outdated, .off:
            // An update that adds access waits for the person's yes (`docs/plugins.md` §7).
            let held = model.heldUpdates[plugin] != nil
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: held ? String(localized: "An update asks for more access. It waits until you allow it.")
                    : AppPluginsModel.line(for: status, title: model.title(of:)),
                fallback: plugin == .push
                    ? String(localized: "Where it's on, Hermes still reaches you.")
                    : String(localized: "Where it's missing, Hermes sends lists and choices as text."),
                docs: HermesDocs.page("user-guide/features/plugins")
            )
        case .failed(let line):
            // A survey that couldn't be read, or a first check that didn't answer in 20 s, is
            // Partly set up with its cause, never Ready (`docs/errors.md` §11 `plugin.gapFailed`).
            return SetupStatus(
                id: id, state: .limited, title: title, detail: line,
                fallback: plugin == .push
                    ? String(localized: "Where it's on, Hermes still reaches you.")
                    : String(localized: "Where it's missing, Hermes sends lists and choices as text."),
                docs: HermesDocs.page("user-guide/features/plugins")
            )
        case .needsBotMode, .offline, .checking, .current:
            return nil
        }
    }

    // MARK: Checking

    @ObservationIgnored private var checking: Task<Void, Never>?
    /// Reads not back yet: a status that depends on one says Checking… rather than Can't check.
    private(set) var pending: Set<Read> = []

    enum Read: Hashable {
        case status, relay, config, update, board, memory, curator, setup, groups, widgets, models, jobs, plugins, host, vault, screen
    }

    /// Statuses that wait on each read while it's out.
    private static let waiting: [Read: Set<String>] = [
        .status: [GatewaySetup.ID.hermes, GatewaySetup.ID.tasks, GatewaySetup.ID.search, GatewaySetup.ID.board, GatewaySetup.ID.relay],
        .relay: [GatewaySetup.ID.relay],
        .config: [GatewaySetup.ID.checkpoints, GatewaySetup.ID.groupChats, GatewaySetup.ID.browser],
        .update: [GatewaySetup.ID.hermes],
        .host: [GatewaySetup.ID.priority],
        .board: [GatewaySetup.ID.board],
        .memory: [GatewaySetup.ID.memory],
        .vault: [GatewaySetup.ID.passwords],
        .screen: [GatewaySetup.ID.botScreen],
        .curator: [GatewaySetup.ID.learned],
        .setup: [GatewaySetup.ID.models],
        .groups: [GatewaySetup.ID.groupChats],
        .widgets: [SetupCenter.widgetsID],
        .models: [GatewaySetup.ID.models],
        .jobs: [GatewaySetup.ID.tasks],
        .plugins: [SetupCenter.notificationsID, SetupCenter.widgetsID],
    ]

    /// The first check is done: from then on a check keeps showing what the last one found.
    private(set) var hasChecked = false

    /// A status as the page shows it: Checking… while a read it needs is out, the first time
    /// round, or when the last check couldn't tell.
    func shown(_ status: SetupStatus) -> SetupStatus {
        guard !hasChecked || status.state == .unknown,
              pending.contains(where: { Self.waiting[$0]?.contains(status.id) == true }) else { return status }
        return .checking(id: status.id, title: status.title)
    }

    /// Reads everything the page shows. Free to run: no model calls, and Hermes caches its update
    /// check for a day. One check at a time, and it carries on if the view that started it goes
    /// (Settings' row starts it, the page joins it).
    func check(userInitiated: Bool = false) async {
        let connected = workspace?.roster?.isConnected == true
        if let checking {
            await checking.value
            // Joined: unless Bot Mode connected/dropped meanwhile or the person explicitly tapped
            // Check Again (which clears live-key rejections), that check read what this one would.
            if !userInitiated && checkedConnected == connected { return }
        }
        checkedConnected = connected
        let task = Task { await runCheck(userInitiated: userInitiated) }
        checking = task
        await task.value
        if checking == task { checking = nil }
    }

    /// Check Again, as the person asks it anywhere in Setup: a stopped Bot Mode connects once
    /// more first, which lifts a refused sign-in's stop, then everything is read again
    /// (`docs/setup.md` §4.1). The checks the page runs by itself go through `check()` and never
    /// lift the stop or clear rejected live-voice keys.
    func checkAgain() async {
        if let roster = workspace?.roster, botMode.checkAgainReconnects {
            await roster.reconnectNow()
        }
        await check(userInitiated: true)
    }

    /// Whether Bot Mode was connected when the last check started.
    @ObservationIgnored private var checkedConnected = false

    /// Each read lands as it comes back, so one slow answer (a busy dashboard) holds up only the
    /// statuses that need it; none waits more than 20 s.
    private func runCheck(userInitiated: Bool = false) async {
        guard let workspace else { return }
        isChecking = true
        defer { isChecking = false }
        // Notification permission comes from PushCenter, which reads it whenever the app comes to
        // the front; awaiting the system for it here could hang the check (it did on a simulator).
        DeviceSetup.shared.refresh()
        // Turned away by an access gateway: Check Again tries the connection itself, so a token
        // fixed on the gateway's side shows here without leaving the page.
        if case .failed(let error) = workspace.connection, error.accessRefusal != nil {
            await workspace.connect()
        }
        let profile = workspace.bot.profileName
        let roster = workspace.roster?.isConnected == true ? workspace.roster : nil
        let linked = workspace.roster
        pending = roster == nil ? (linked == nil ? [.models, .jobs] : [.models, .jobs, .relay]) : Set(Self.waiting.keys).subtracting([.relay])
        let gateway = workspace.client
        var reads: [Task<Void, Never>] = [
            Task { await self.read(.models) { await workspace.loadModelOptions() } },
            Task {
                // Active tasks whose last run didn't work or whose results didn't arrive.
                let jobs = await self.read(.jobs) { try? await gateway?.jobs() } ?? []
                self.reads.taskProblems = jobs.filter { !$0.isPaused && ($0.hasFailed || $0.deliveryFailed || $0.missedRun) }
            },
        ]
        if let roster {
            let client = roster.backendClient
            reads += [
                Task {
                    let status = await self.read(.status) { try? await client.status() }
                    self.reads.version = status?.version
                    self.reads.gatewayRunning = status?.gatewayRunning
                    self.reads.searchIndexRebuilding = status?.searchIndexRebuilding ?? false
                    self.landRelay(status)
                },
                Task {
                    self.reads.config = await self.read(.config) { try? await client.config(profile: profile) }
                    if let config = self.reads.config { self.workspace?.inAppBrowser.read(BrowserSettings(config: config)) }
                },
                Task { self.reads.update = await self.read(.update) { try? await client.hermesUpdateCheck() } },
                Task { self.reads.board = await self.read(.board) { try? await client.boardAvailability() } },
                Task { self.reads.memory = await self.read(.memory) { try? await client.memoryStatus(profile: profile) } },
                Task { self.reads.curator = await self.read(.curator) { try? await client.curatorStatus(profile: profile) } },
                Task {
                    // Passwords (`docs/web.md` §3): an older Hermes answers "unknown method".
                    let sources: Result<[VaultSource], any Error>? = await self.read(.vault) {
                        await .awaiting {
                            try await VaultClient(profile: profile) { method, params in
                                try await roster.request(method, params, timeout: .seconds(20))
                            }.sources()
                        }
                    }
                    switch sources {
                    case .success(let sources)?:
                        self.reads.vaultSources = sources
                        self.reads.vaultMissing = false
                    case .failure(let error)?:
                        self.reads.vaultSources = nil
                        self.reads.vaultMissing = HermesVersionGap.isMissing(error)
                    case nil:
                        self.reads.vaultSources = nil
                    }
                },
                Task {
                    let setup = await self.read(.setup) {
                        try? await roster.request("setup.status", profile.map { ["profile": .string($0)] } ?? [:], timeout: .seconds(20))
                    }
                    self.reads.providerConfigured = setup?["provider_configured"]?.boolValue
                },
                Task {
                    // Read like the roster's poll does (`docs/bots-groups-skills.md` §2): a failed
                    // check is no answer, and an older Hermes's "unknown method" is one.
                    let read: Result<JSONValue, any Error> = await self.read(.groups) {
                        await .awaiting { try await roster.request("groups.capabilities", timeout: .seconds(20)) }
                    }
                    var groups = GroupRoomsAvailability()
                    groups.capabilitiesRead(read)
                    self.reads.groupDriver = groups.driver
                    self.reads.groupsMissing = groups.hermesMissing
                },
                Task { await self.read(.widgets) { await workspace.widgets.checkSupport(client: workspace.client, roster: roster) } },
                // The app's plugins in every profile (`docs/plugins.md` §2).
                Task { await self.read(.plugins) { await workspace.plugins.check() } },
                Task { self.land(await self.read(.host) { await self.readHostPriority(roster: roster) }) },
                Task {
                    // Whether the host can give a Bot a screen (`docs/setup.md` §4.21); an older
                    // Hermes answers "unknown method", and the row stays away.
                    let status = await self.read(.screen) { try? await roster.request("display.status", profile.map { ["profile": .string($0)] } ?? [:], timeout: .seconds(20)) }
                    self.reads.botScreen = status.map(BotScreenStatus.init(json:))
                },
            ]
        } else if let linked {
            // Bot Mode isn't connected, maybe because the gateway its chats run on isn't running
            // (4513): `/api/status` still answers, and says where chats stand (`docs/setup.md`
            // §4.25).
            let client = linked.backendClient
            reads.append(Task { self.landRelay(await self.read(.relay) { try? await client.status() }) })
        }
        // Voice keeps its own statuses (`docs/voice.md` §6.1), Can't check without Bot Mode.
        // Explicit Check Again / pull-to-refresh clears stale rejected-key markers; automatic
        // reads preserve them.
        reads.append(Task { await workspace.voiceSetup.checkSetup(userInitiated: userInitiated) })
        for read in reads { await read.value }
        pending = []
        hasChecked = true
    }

    @ObservationIgnored private var relayWatch: Task<Void, Never>?

    /// `/api/status` is back. While Hermes says its gateway is starting, the row reads it again
    /// every 4 s until it isn't (`docs/setup.md` §4.25), up to `SessionRelay.rereadLimit` times.
    private func landRelay(_ status: BackendStatus?) {
        reads.sessionRelay = status?.sessionRelay
        reads.activeAgents = status?.activeAgents ?? 0
        guard status?.sessionRelay == .starting else {
            relayWatch?.cancel()
            relayWatch = nil
            return
        }
        guard relayWatch == nil, let client = workspace?.roster?.backendClient else { return }
        relayWatch = Task { [weak self] in
            for _ in 0..<SessionRelay.rereadLimit {
                try? await Task.sleep(for: SessionRelay.rereadEvery)
                guard !Task.isCancelled, let status = try? await client.status() else { continue }
                guard !Task.isCancelled, let self else { return }
                self.reads.sessionRelay = status.sessionRelay
                self.reads.activeAgents = status.activeAgents
                if status.sessionRelay != .starting { break }
            }
            self?.relayWatch = nil
        }
    }

    /// One read, cancelled after 20 s (its `try?` answers nil then), and taken off `pending`
    /// when it's back.
    private func read<Value: Sendable>(_ which: Read, _ work: @escaping @MainActor () async -> Value) async -> Value {
        let started = ContinuousClock.now
        let task = Task { await work() }
        let timeout = Task {
            try? await Task.sleep(for: .seconds(20))
            task.cancel()
        }
        let value = await task.value
        timeout.cancel()
        pending.remove(which)
        Self.logger.debug("setup read \(String(describing: which), privacy: .public) took \(String(describing: ContinuousClock.now - started), privacy: .public)")
        return value
    }

    /// A host read is back. Seeing the gateway at full priority again puts the Mac's notice back
    /// in play for the next time something resets it.
    private func land(_ host: (priority: GatewaySetupFacts.HostPriority, isThisMac: Bool)) {
        reads.hostPriority = host.priority
        reads.hostIsThisMac = host.isThisMac
        priorityCheckedAt = .now
        if case .report(let report) = host.priority, report.throttledGateway == nil, priorityNoticeDismissed {
            priorityNoticeDismissed = false
            UserDefaults.standard.removeObject(forKey: Self.noticeKey(workspace?.bot.id))
        }
    }

    /// How the gateway's Mac schedules Hermes (`docs/setup.md` §4.17): the push plugin's
    /// `/app-push host`. On the Mac, a gateway on this Mac is read here when the plugin is older.
    private func readHostPriority(roster: BotRoster) async -> (priority: GatewaySetupFacts.HostPriority, isThisMac: Bool) {
        let push = AppPushClient(transport: { try await roster.request($0, $1, timeout: .seconds(20)) })
        var priority: GatewaySetupFacts.HostPriority
        do {
            priority = .report(try await push.host())
        } catch AppPushClient.Failure.notInstalled {
            priority = .noPlugin
        } catch AppPushClient.Failure.refused(let reason) where reason.contains("unknown command") {
            priority = .pluginTooOld
        } catch {
            priority = .failed
        }
        #if os(macOS)
        if case .report(let report) = priority, let id = report.machineID {
            return (priority, id == LocalLaunchJobs.machineID)
        }
        guard let host = workspace?.bot.baseURL.host(),
              await Task.detached(operation: { LocalLaunchJobs.isThisMac(host: host) }).value
        else { return (priority, false) }
        if case .report = priority { return (priority, true) }
        return (.report(await Task.detached(operation: { LocalLaunchJobs.report() }).value), true)
        #else
        return (priority, false)
        #endif
    }

    // MARK: Priority beyond Setup (`docs/setup.md` §4.17)

    /// The Mac's notice beside Settings: the gateway runs at background priority, until it's set
    /// back or the person says Not Now. Nil on other devices.
    var priorityNotice: PriorityNotice? {
        #if os(macOS)
        priorityNoticeDismissed ? nil : GatewaySetup.priorityNotice(facts)
        #else
        nil
        #endif
    }

    /// Not Now: the notice stays away until the gateway is seen at full priority again.
    func dismissPriorityNotice() {
        priorityNoticeDismissed = true
        UserDefaults.standard.set(true, forKey: Self.noticeKey(workspace?.bot.id))
    }

    private static func noticeKey(_ gatewayID: UUID?) -> String {
        "setup.priorityNoticeDismissed.\(gatewayID?.uuidString ?? "")"
    }

    /// Bot Mode came online: on the Mac, read how the gateway's Mac runs Hermes, at most hourly,
    /// so the notice doesn't wait for Settings. One plugin command, no model calls.
    func connected() {
        #if os(macOS)
        guard priorityRead == nil, priorityCheckedAt.map({ Date.now.timeIntervalSince($0) > 3600 }) ?? true,
              let roster = workspace?.roster, roster.isConnected else { return }
        priorityRead = Task { [weak self] in
            guard let self else { return }
            land(await read(.host) { await self.readHostPriority(roster: roster) })
            priorityRead = nil
        }
        #endif
    }

    /// After an update or restart the app ran: Hermes wrote the gateway's plist again on the way,
    /// so read how its Mac runs it once Bot Mode is back, for up to two minutes while the dashboard
    /// restarts. On this Mac, when the gateway ran at full priority before (`before`), the app
    /// puts it back by itself; otherwise the run's result says what came of it. `afterRestart`
    /// waits for `hermes gateway restart` to finish first, for a restart that has no job here.
    private func readPriority(after ref: GatewayJob.Ref?, before: GatewaySetupFacts.HostPriority?, afterRestart: Bool = false) {
        priorityRead?.cancel()
        priorityRead = Task { [weak self] in
            if afterRestart {
                // Hermes writes the plist while the restart runs, so a read before its end would
                // see it as it was.
                for _ in 0..<60 {
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled else { return }
                    if let status = try? await client?.actionStatus("gateway-restart", lines: 1), !status.running { break }
                }
            }
            for attempt in 0..<12 {
                if attempt > 0 { try? await Task.sleep(for: .seconds(10)) }
                guard let self, !Task.isCancelled else { return }
                guard let roster = workspace?.roster, roster.isConnected else { continue }
                let host = await read(.host) { await self.readHostPriority(roster: roster) }
                guard !Task.isCancelled else { return }
                guard case .report = host.priority else { continue }
                land(host)
                if let ref { priorityReadAfter.insert(ref) }
                #if os(macOS)
                if GatewaySetup.restoresPriority(before: before, after: facts) {
                    await restorePriority(after: ref, roster: roster)
                }
                #endif
                break
            }
            self?.priorityRead = nil
        }
    }

    /// A restart the app ran outside Settings → Setup and the chat (Apps and Tools → Plugins'
    /// Restart Gateway): Hermes wrote the gateway's plist the same way, so the same read and
    /// putting back follow. With no result to show them on, the Mac's notice says when it stays.
    func followRestart() {
        readPriority(after: nil, before: reads.hostPriority, afterRestart: true)
    }

        /// The read before a run: one still on its way (Bot Mode just connected) is waited for, so a
    /// run started straight away still knows whether there's priority to put back.
    private func notePriorityBefore(_ ref: GatewayJob.Ref) async {
        guard priorityBefore[ref] == nil, let pending = priorityRead else { return }
        await pending.value
        priorityBefore[ref] = reads.hostPriority
    }

    private static func gatewayThrottled(_ priority: GatewaySetupFacts.HostPriority?) -> Bool {
        if case .report(let report)? = priority { return report.throttledGateway != nil }
        return false
    }

    // MARK: Fixes (each only on the person's tap)

    var client: BackendClient? { workspace?.roster?.backendClient }
    private var profile: String? { workspace?.bot.profileName }

    /// Undo for Files: `checkpoints.enabled` (`docs/checkpoints.md`).
    func turnOnCheckpoints() async {
        await fix { try await $0.setCheckpointsEnabled(true, profile: self.profile) }
    }

    /// The Board: `kanban` out of `plugins.disabled`.
    func turnOnBoard() async {
        await fix { try await $0.enableBoard() }
    }

    /// Tidying: `curator.enabled`, or out of pause.
    func turnOnTidying() async {
        let paused = reads.curator?.enabled == true && reads.curator?.paused == true
        await fix { client in
            if paused {
                try await client.setCuratorPaused(false, profile: self.profile)
            } else {
                try await client.updateConfig(.object(["curator": .object(["enabled": .bool(true)])]), profile: self.profile)
            }
        }
    }

    /// Group chats: `dashboard.turn_isolation` off. The person confirms first: isolation keeps
    /// a busy dashboard answering.
    func turnOffTurnIsolation() async {
        await fix { try await $0.updateConfig(.object(["dashboard": .object(["turn_isolation": .bool(false)])]), profile: self.profile) }
    }

    #if os(macOS)
    /// Run at Full Priority is restarting Hermes's services on this Mac.
    private(set) var isRaisingPriority = false
    /// Fix… just put Hermes back at full priority: the Mac's notice says so for a moment
    /// (`macPriorityNoticeRestored`) before it goes.
    private(set) var priorityPutBack = false
    @ObservationIgnored private var putBackShown: Task<Void, Never>?

    /// Run at Full Priority (`docs/setup.md` §4.17): Hermes's throttled jobs on this Mac get
    /// `ProcessType Interactive` and are reloaded. The person confirms first: replies in progress
    /// stop, and Bot Mode reconnects by itself.
    func runAtFullPriority() {
        guard !isRaisingPriority, reads.hostIsThisMac, case .report(let report)? = reads.hostPriority else { return }
        Task {
            let failed = await raisePriority(report.throttled)
            if !failed.isEmpty {
                fixError = String(localized: "launchd didn't start \(failed.joined(separator: ", ")) again. Check Again in a minute, or use the steps on this page in Terminal.")
            }
            await check()
            if failed.isEmpty, GatewaySetup.priorityNotice(facts) == nil { showPutBack() }
        }
    }

    /// "Put Hermes back at full priority, as it was" in the Mac's notice for 4 s.
    private func showPutBack() {
        putBackShown?.cancel()
        priorityPutBack = true
        putBackShown = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.priorityPutBack = false
        }
    }

    /// After the app's own update or restart on this Mac: the gateway goes back to full priority
    /// the way Run at Full Priority does it, without asking again, since the person had it there
    /// and the run they started is what took it. Then a read, so the result says how it went: a
    /// gateway still throttled shows the reset with Run at Full Priority….
    private func restorePriority(after ref: GatewayJob.Ref?, roster: BotRoster) async {
        guard !isRaisingPriority, case .report(let report)? = reads.hostPriority else { return }
        if let ref { priorityRestores[ref] = .restoring }
        let failed = await raisePriority(GatewaySetup.jobsToRestore(report))
        if !failed.isEmpty {
            Self.logger.error("putting priority back left \(failed.count, privacy: .public) jobs unloaded")
        }
        if roster.isConnected {
            land(await read(.host) { await self.readHostPriority(roster: roster) })
        }
        if let ref { priorityRestores[ref] = failed.isEmpty ? .restored : nil }
    }

    /// Sets the jobs Interactive and reloads those that need it, off the main actor. Returns the
    /// labels launchd didn't load again.
    private func raisePriority(_ jobs: [GatewayHostReport.Job]) async -> [String] {
        isRaisingPriority = true
        defer { isRaisingPriority = false }
        return await Task.detached { LocalLaunchJobs.runAtFullPriority(jobs) }.value
    }
    #endif

    // MARK: Long jobs: updating Hermes, restarting the gateway

    @ObservationIgnored private var updating: Task<Void, Never>?
    @ObservationIgnored private var restarting: Task<Void, Never>?

    static let needsBotModeToUpdate = String(localized: "Bot Mode isn't connected, so the app can't update Hermes.")
    static let needsBotModeToRestart = String(localized: "Bot Mode isn't connected, so the app can't restart the gateway.")

    var isUpdatingHermes: Bool {
        switch updateRun {
        case .starting?, .running?: true
        default: false
        }
    }

    /// A run as the page and the chat card show it: the current one live, earlier ones as they
    /// ended.
    func job(_ ref: GatewayJob.Ref) -> GatewayJob? {
        guard currentJobs[ref.kind] == ref else { return pastJobs[ref] }
        return currentJob(ref.kind)
    }

    func currentJob(_ kind: GatewayJob.Kind) -> GatewayJob? {
        let name = workspace?.bot.name ?? ""
        let started = jobStarts[kind] ?? .now
        var job = switch kind {
        case .update: updateRun.map { GatewayJob.update($0, log: updateLog, started: started, gatewayName: name) }
        case .restart: restartRun.map { GatewayJob.restart($0, log: restartLog, started: started, gatewayName: name) }
        }
        // Live: Run at Full Priority, or the same fix in Terminal, takes it away again.
        if let ref = currentJobs[kind] {
            if priorityRestores[ref] == .restoring {
                job?.priorityRestore = .restoring
            } else if priorityReadAfter.contains(ref) {
                job?.priorityReset = GatewaySetup.priorityReset(facts, after: kind, wasThrottled: Self.gatewayThrottled(priorityBefore[ref]))
                if job?.priorityReset == nil, priorityRestores[ref] == .restored { job?.priorityRestore = .restored }
            }
        }
        return job
    }

    /// Numbers a new run of `kind`, keeping the one before as it ended.
    private func beginJob(_ kind: GatewayJob.Kind) -> GatewayJob.Ref {
        if let previous = currentJobs[kind], let ended = currentJob(kind) {
            pastJobs[previous] = ended
        }
        let ref = GatewayJob.Ref(kind: kind, number: (currentJobs[kind]?.number ?? 0) + 1)
        currentJobs[kind] = ref
        jobStarts[kind] = .now
        priorityBefore[ref] = reads.hostPriority
        return ref
    }

    /// The dashboard restarts during an update, so polls fail for a while; this long without an
    /// answer, the app stops following it.
    private static let lostTouchAfter = Duration.seconds(600)
    /// Not running and no exit code: right after a restart Hermes's record of the run can lag.
    private static let unknownAfter = Duration.seconds(90)
    /// The dashboard reads the log on each poll, as Hermes's own dashboard does every 1.5 s;
    /// Telegram gets new lines every 4 s.
    private static let pollEvery = Duration.seconds(2)

    /// Updates Hermes Agent on the gateway (`docs/setup.md` §4.2), then follows it and its lines
    /// until it's done. From Settings the person confirms first; /update is the confirmation in a
    /// chat. An update already running is the one returned. Nil without Bot Mode.
    @discardableResult
    func updateHermes() -> GatewayJob.Ref? {
        if updating != nil { return currentJobs[.update] }
        guard let client else { return nil }
        let ref = beginJob(.update)
        updateRun = .starting
        updateLog = ActionLog()
        updating = Task { [weak self] in
            await self?.runUpdate(client, ref: ref)
            self?.updating = nil
        }
        return ref
    }

    private func runUpdate(_ client: BackendClient, ref: GatewayJob.Ref) async {
        await notePriorityBefore(ref)
        let actionID: String?
        do {
            switch try await client.startHermesUpdate() {
            case .refused(let message, let command):
                updateRun = .refused(message: message, command: command)
                return
            case .started(let id):
                actionID = id
            }
        } catch {
            Self.logger.error("hermes update failed to start: \(String(describing: type(of: error)), privacy: .public)")
            updateRun = .couldNotStart(message: error.localizedDescription)
            return
        }
        updateRun = .running
        var lastAnswer = ContinuousClock.now
        var unknownSince: ContinuousClock.Instant?
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pollEvery)
            if Task.isCancelled { return }
            // Bot Mode signs in again after the restart, with a new client.
            guard let current = self.client, let status = try? await current.hermesUpdateStatus() else {
                if lastAnswer.duration(to: .now) > Self.lostTouchAfter {
                    updateRun = .lostTouch
                    return
                }
                continue
            }
            lastAnswer = .now
            updateLog.merge(tail: status.lines, name: "hermes-update", actionID: actionID)
            switch status.outcome(actionID: actionID) {
            case nil:
                unknownSince = nil
            case .unknown?:
                let since = unknownSince ?? .now
                unknownSince = since
                if since.duration(to: .now) > Self.unknownAfter {
                    updateRun = .finished(.unknown)
                    readPriority(after: ref, before: priorityBefore[ref])
                    return
                }
            case let outcome?:
                updateRun = .finished(outcome)
                await check()
                // Hermes restarted on the way unless the update stopped before it.
                if case .failed = outcome {} else { readPriority(after: ref, before: priorityBefore[ref]) }
                return
            }
        }
    }

    /// Runs a restart, or hands back its warning when replies are running on the gateway
    /// (`alertRestartRunning`, `docs/plugins.md` §2): every Restart Gateway goes through here, and
    /// the view asks. `active_agents` is read fresh, waiting at most 3 s before it goes by the
    /// last read.
    func confirmingRestart(_ perform: @escaping @MainActor () async -> Void) async -> PendingRestart? {
        guard let warning = RestartWarning(running: await runningReplies(), host: workspace?.bot.name ?? "") else {
            await perform()
            return nil
        }
        return PendingRestart(warning: warning, perform: perform)
    }

    private func runningReplies() async -> Int {
        guard let client = workspace?.roster?.backendClient else { return reads.activeAgents }
        let read = Task { try? await client.status() }
        let timeout = Task {
            try? await Task.sleep(for: RestartWarning.readTimeout)
            read.cancel()
        }
        let status = await read.value
        timeout.cancel()
        if let status { reads.activeAgents = status.activeAgents }
        return reads.activeAgents
    }

    /// Restarts the gateway (`hermes gateway restart`, which gives running chats and tasks a
    /// short time to finish, then stops them), then follows its lines until it's back. A restart already running is the
    /// one returned. Nil without Bot Mode.
    @discardableResult
    func restartGateway() -> GatewayJob.Ref? {
        if restarting != nil { return currentJobs[.restart] }
        guard let client else { return nil }
        let ref = beginJob(.restart)
        restartRun = .starting
        restartLog = ActionLog()
        restarting = Task { [weak self] in
            await self?.runRestart(client, ref: ref)
            self?.restarting = nil
        }
        return ref
    }

    private func runRestart(_ client: BackendClient, ref: GatewayJob.Ref) async {
        await notePriorityBefore(ref)
        do {
            try await client.restartGateway()
        } catch {
            Self.logger.error("gateway restart failed to start: \(String(describing: type(of: error)), privacy: .public)")
            restartRun = .couldNotStart(message: error.localizedDescription)
            return
        }
        restartRun = .running
        var lastAnswer = ContinuousClock.now
        var unknownSince: ContinuousClock.Instant?
        while !Task.isCancelled {
            try? await Task.sleep(for: Self.pollEvery)
            if Task.isCancelled { return }
            guard let current = self.client, let status = try? await current.actionStatus("gateway-restart", lines: 300) else {
                if lastAnswer.duration(to: .now) > Self.lostTouchAfter {
                    restartRun = .lostTouch
                    return
                }
                continue
            }
            lastAnswer = .now
            restartLog.merge(tail: status.lines, name: "gateway-restart")
            guard !status.running else { continue }
            switch status.exitCode {
            case 0?:
                restartRun = .succeeded
                await check()
                readPriority(after: ref, before: priorityBefore[ref])
                return
            case let code?:
                restartRun = .failed(exitCode: code)
                return
            case nil:
                // Not running and no exit code: the dashboard restarted and forgot the run.
                let since = unknownSince ?? .now
                unknownSince = since
                if since.duration(to: .now) > Self.unknownAfter {
                    restartRun = .lostTouch
                    return
                }
            }
        }
    }

    func tearDown() {
        updating?.cancel()
        updating = nil
        restarting?.cancel()
        restarting = nil
        priorityRead?.cancel()
        priorityRead = nil
        relayWatch?.cancel()
        relayWatch = nil
        checking?.cancel()
    }

    private func fix(_ change: @escaping (BackendClient) async throws -> Void) async {
        guard let client else {
            fixError = String(localized: "Bot Mode isn't connected, so the app can't change this setting.")
            return
        }
        do {
            try await change(client)
        } catch {
            Self.logger.error("setup fix failed: \(String(describing: type(of: error)), privacy: .public)")
            fixError = error.localizedDescription
        }
        await check()
    }
}

/// A Restart Gateway waiting on the person's answer to its warning (`alertRestartRunning`).
struct PendingRestart: Identifiable {
    let id = UUID()
    let warning: RestartWarning
    let perform: @MainActor () async -> Void
}
