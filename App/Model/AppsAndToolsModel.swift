import Foundation
import HermesKit
import SwiftUI
import Observation

/// What Hermes on one gateway can reach (`docs/connections.md`): apps, MCP servers, plugins and
/// built-in toolsets. Every list keeps its last known value, so an offline gateway still shows
/// it (dimmed); every action re-reads what it changed, so the page follows the gateway without a
/// manual refresh. Secrets go one way and are never kept here.
@MainActor
@Observable
final class AppsAndToolsModel {
    enum Tab: String, CaseIterable, Identifiable {
        case apps, mcp, plugins, builtIn

        var id: String { rawValue }

        var title: String {
            switch self {
            case .apps: String(localized: "Apps")
            case .mcp: String(localized: "MCP")
            case .plugins: String(localized: "Plugins")
            case .builtIn: String(localized: "Built-in")
            }
        }
    }

    /// A connected app: its state, catalog entry, accounts and tool count.
    nonisolated struct ConnectedApp: Identifiable, Hashable, Sendable {
        var row: ConnectorRow
        var entry: ConnectorCatalogEntry?
        var accounts: [ConnectorAccount]
        var toolCount: Int?

        var id: String { row.connector }
        var name: String { entry?.name ?? row.connector.capitalized }
        var description: String { entry?.description ?? "" }
        var logoURL: URL? { entry?.logoURL }
        var needsAttention: Bool { row.needsAttention || accounts.contains { $0.status.needsAttention && $0.active } }
        /// Which of signed out, access removed or sign-in failed, for the row's tag.
        var attentionStatus: ConnectorStatus? {
            accounts.first { $0.status.needsAttention && $0.active }?.status ?? (row.needsAttention ? row.status : nil)
        }
        /// The account Hermes uses.
        var activeAccount: ConnectorAccount? { accounts.first(where: \.active) ?? accounts.first }
    }

    /// What a plugin brings, gathered from its toolset, its MCP servers and its skills.
    struct PluginAdds: Hashable {
        var tools: [String] = []
        var skills: [String] = []
    }

    /// An update that widens a plugin's access, waiting for the person.
    struct UpdateConsent: Identifiable, Hashable {
        let plugin: HermesPlugin
        let lines: [String]
        var id: String { plugin.key }
    }

    /// What Hermes said after a plugin action: warnings, keys it still needs, a restart.
    struct PluginNotes: Identifiable, Hashable {
        let id = UUID()
        let pluginName: String
        let result: PluginActionResult
    }

    /// Weak: the workspace owns this model (`BotWorkspace.appsAndTools`), and a strong
    /// reference back kept a removed gateway's whole graph alive.
    @ObservationIgnored private(set) weak var workspace: BotWorkspace?

    // MARK: State

    var tab: Tab = .apps

    /// What the page shows on top (iPhone, iPad): rows with a switch open on a tap, no chevron.
    enum Route: Hashable {
        case app(String), server(String), plugin(String)
        /// A plugin's review (`pluginReview`), the app's own page of one of its plugins, and the
        /// hub's lists (`docs/plugins.md` §4).
        case review(PluginSubject), appPlugin(String), pluginCatalog, hiddenSuggestions, installedPlugins
    }

    var route: Route?
    /// The Mac: a catalog plugin a `plugin/install?catalog=` link asked for, for the Settings
    /// window's Apps & Tools to open its review (iPhone and iPad keep it on `WindowRouter`).
    var installRequest: String?
    /// Sheets the plugin hub opens, kept here so they hang off the page, not a Form section.
    var installsFromGit = false
    var pluginKeysFor: HermesPlugin?
    /// The profile this page manages (the gateway's own, or the root).
    var scopeProfile: String { profileName ?? "default" }
    private(set) var hasLoaded = false
    private(set) var isLoading = false

    private(set) var appsAvailable = true
    /// Why apps aren't available (`connectors.list available: false`): Hermes's gate is the
    /// `tools.connectors` switch, then a Nous account that includes them (`docs/setup.md` §4.5).
    enum AppsBlock: Equatable { case signIn, turnedOff, notIncluded }
    private(set) var appsBlock = AppsBlock.signIn
    /// The apps as the gateway last listed them.
    private var gatewayApps: [ConnectedApp] = []
    private var appChanges = PendingChanges<ConnectedApp>()
    /// Connected apps, with every change still on its way (`docs/chat.md` §4a).
    var apps: [ConnectedApp] { appChanges.applied(to: gatewayApps) }
    private(set) var catalog: [ConnectorCatalogEntry] = []
    private(set) var toolLists: [String: ConnectorToolList] = [:]
    private(set) var policy: ConnectorPolicy?
    /// Tool switches still on their way to the policy.
    private var toolChanges = PendingChanges<ToolChoice>()
    /// Why the apps didn't refresh, or why the page couldn't tell whether they're off, signed out
    /// or not in the plan (`docs/errors.md` §11.2 `conn.appReason`, `conn.blockUnread`).
    private(set) var appsError: Problem?
    /// The apps listed, but their catalog entries, accounts, tool switches or tool counts didn't
    /// refresh: the rows keep what Hermes had last and say so (`docs/errors.md` §15.4).
    private(set) var appsDetailsError: Problem?

    private var gatewayServers: [McpServer] = []
    private var serverChanges = PendingChanges<McpServer>()
    var servers: [McpServer] { serverChanges.applied(to: gatewayServers) }
    private(set) var presets: [McpPreset] = []
    /// The last test of each server: how a failed one says why.
    private(set) var serverTests: [String: McpTestResult] = [:]
    /// Why the server list didn't refresh, shown over the list it had too (`docs/errors.md`
    /// §11.2 `mcp.listFailed`).
    private(set) var serversError: Problem?
    /// The servers listed, but the suggested ones didn't refresh (`docs/errors.md` §15.4).
    private(set) var presetsError: Problem?
    /// Why Add and Test didn't add the server, shown inside its sheet (`mcp.addFailed`).
    var addProblem: Problem?
    /// Why Install from Git didn't install, shown inside its sheet (`plugin.installOther`).
    var gitProblem: Problem?

    private var gatewayPlugins: [HermesPlugin] = []
    private var pluginChanges = PendingChanges<HermesPlugin>()
    var plugins: [HermesPlugin] { pluginChanges.applied(to: gatewayPlugins) }
    private(set) var catalogPlugins: [CatalogPlugin] = []
    private(set) var pluginAdds: [String: PluginAdds] = [:]
    /// Why the plugin list didn't refresh (`docs/errors.md` §11.3 `plugin.listFailed`), shown
    /// over the list it had too, which may be out of date.
    private(set) var pluginsError: Problem?
    /// The plugins listed, but the catalog or what each one adds didn't refresh: the rows keep
    /// what Hermes had last and say so (`docs/errors.md` §15.4).
    private(set) var pluginsDetailsError: Problem?

    private var gatewayToolsets: [BuiltInToolset] = []
    private var toolsetChanges = PendingChanges<BuiltInToolset>()
    var toolsets: [BuiltInToolset] { toolsetChanges.applied(to: gatewayToolsets) }
    /// Why the toolset list didn't refresh, as `pluginsError`.
    private(set) var toolsetsError: Problem?
    /// On, but with no key on the gateway: Hermes leaves their tools out (`docs/setup.md` §4.5).
    private(set) var toolsetsWithoutKeys: Set<String> = []
    /// The last read of which toolsets need a key failed.
    private(set) var keysUnread = false
    /// The toolset Add a Key is open for.
    var addingKeyFor: BuiltInToolset?

    /// Steps that didn't go through, each said once in the alert, oldest first, so a second
    /// refusal never hides the first (`docs/errors.md` §11.2 `conn.refusedChange`).
    private(set) var notes: [AppsNote] = []
    /// The note the alert shows now.
    var note: AppsNote? { notes.first }
    /// A sign-in under way (slug or server name).
    private(set) var signingIn: String?
    /// Work under way on one item (key of the row).
    private(set) var busy: Set<String> = []
    var consent: UpdateConsent?
    var pluginNotes: PluginNotes?
    /// A restart from Try Again waiting on the running-replies warning (`alertRestartRunning`).
    var pendingRestart: PendingRestart?
    /// Try Again on a failed restart is reading whether replies run (up to 3 s).
    @ObservationIgnored private var isConfirmingRestart = false

    init(workspace: BotWorkspace) {
        self.workspace = workspace
    }

    // MARK: Gateway

    private var roster: BotRoster? { workspace?.roster }

    /// Apps and Tools speak the gateway protocol: Bot Mode's socket.
    var isOnline: Bool { roster?.isConnected ?? false }
    /// Bot Mode is linked, so the app can restart the gateway itself.
    var canRestartGateway: Bool { roster != nil }
    var needsBotMode: Bool { roster == nil }
    /// Why Bot Mode isn't connected, in one sentence, for the offline note (`docs/errors.md`
    /// §11 conn.offlineNote): nil while it's only connecting or reconnecting.
    var offlineCause: String? {
        guard !isOnline, let problem = roster?.state.problem else { return nil }
        return Problem.shortCause(of: problem)
    }
    var gatewayName: String { workspace?.bot.name ?? "" }
    private var profileName: String? { workspace?.bot.profileName }

    private var client: ConnectionsClient? {
        guard let roster, roster.isConnected else { return nil }
        return ConnectionsClient(profile: profileName) { method, params in
            try await roster.request(method, params)
        }
    }

    // MARK: Summary

    var connectedApps: [ConnectedApp] { apps }

    /// Catalog apps not connected yet.
    var addableApps: [ConnectorCatalogEntry] {
        let connected = Set(apps.map(\.id))
        return catalog.filter { !connected.contains($0.slug) }
    }

    var installedPlugins: [HermesPlugin] { plugins.filter { !$0.isBundled } }
    var bundledPlugins: [HermesPlugin] { plugins.filter(\.isBundled) }

    /// Expired or revoked apps and MCP servers that couldn't connect.
    var needsYouCount: Int {
        apps.filter(\.needsAttention).count + servers.filter { $0.enabled && $0.status == .failed }.count
    }

    /// "4 apps · 4 MCP servers · 1 needs you".
    var summary: String {
        guard hasLoaded else { return isOnline ? String(localized: "Loading…") : String(localized: "Not connected") }
        var parts: [String] = []
        if appsAvailable {
            parts.append(apps.count == 1 ? String(localized: "1 app") : String(localized: "\(apps.count) apps"))
        }
        parts.append(servers.count == 1 ? String(localized: "1 MCP server") : String(localized: "\(servers.count) MCP servers"))
        if needsYouCount > 0 {
            parts.append(needsYouCount == 1 ? String(localized: "1 needs you") : String(localized: "\(needsYouCount) need you"))
        }
        return parts.joined(separator: " · ")
    }

    /// "7 built-in tools on · 4 apps · 4 MCP servers" (Skills' Tools and Apps row).
    var toolsSummary: String {
        guard hasLoaded else { return summary }
        let builtIn = BuiltInToolsetInfo.main.filter { name in toolsets.contains { $0.name == name && $0.enabled } }.count
        var parts = [String(localized: "\(builtIn) built-in tools on")]
        if appsAvailable {
            parts.append(apps.count == 1 ? String(localized: "1 app") : String(localized: "\(apps.count) apps"))
        }
        parts.append(servers.count == 1 ? String(localized: "1 MCP server") : String(localized: "\(servers.count) MCP servers"))
        return parts.joined(separator: " · ")
    }

    // MARK: Loading

    func load() async {
        guard let client else { return }
        isLoading = true
        defer {
            isLoading = false
            hasLoaded = true
        }
        async let apps: Void = loadApps(client)
        async let servers: Void = loadServers(client)
        async let plugins: Void = loadPlugins(client)
        async let toolsets: Void = loadToolsets(client)
        _ = await (apps, servers, plugins, toolsets)
    }

    private func loadApps(_ client: ConnectionsClient) async {
        do {
            let (available, rows) = try await client.connectors()
            appsAvailable = available
            guard available else {
                gatewayApps = []
                appsError = nil
                appsDetailsError = nil
                await readAppsBlock()
                return
            }
            async let catalog = client.catalog()
            async let accounts = client.accounts()
            async let policy = client.policy()
            // Each read that fails keeps what Hermes had last, and the first failure says so.
            var detailsFailure: (any Error)?
            var entries = self.catalog
            do { entries = try await catalog } catch { detailsFailure = detailsFailure ?? error }
            var allAccounts = gatewayApps.flatMap(\.accounts)
            do { allAccounts = try await accounts } catch { detailsFailure = detailsFailure ?? error }
            do { self.policy = try await policy } catch { detailsFailure = detailsFailure ?? error }
            self.catalog = entries
            var lists = toolLists
            await withTaskGroup(of: (String, Result<ConnectorToolList, any Error>).self) { group in
                for row in rows where row.connected {
                    group.addTask {
                        // Built first and returned once: at -O, Swift 6.4 drops the key from a tuple
                        // returned both in a `do` that awaits and in its `catch` (swiftlang/swift#92698),
                        // and the loop below then read a string nobody wrote, which crashed Skills.
                        let list: Result<ConnectorToolList, any Error>
                        do { list = .success(try await client.tools(of: row.connector)) } catch { list = .failure(error) }
                        return (row.connector, list)
                    }
                }
                for await (slug, list) in group {
                    switch list {
                    case .success(let list): lists[slug] = list
                    case .failure(let error): detailsFailure = detailsFailure ?? error
                    }
                }
            }
            appsDetailsError = detailsFailure.map {
                Problem.pluginList($0, what: String(localized: "the apps’ accounts and tools"), gateway: gatewayName, stale: true)
            }
            toolLists = lists
            gatewayApps = rows.filter(\.connected).map { row in
                ConnectedApp(
                    row: row,
                    entry: entries.first { $0.slug == row.connector },
                    accounts: allAccounts.filter { $0.connector == row.connector && !$0.disabled },
                    toolCount: lists[row.connector]?.tools.count
                )
            }
            appsError = nil
        } catch {
            if ConnectorErrorReason(error: error) == .needsNousAuth {
                appsAvailable = false
                gatewayApps = []
                appsError = nil
                appsBlock = .signIn
            } else {
                appsError = .pluginList(error, what: String(localized: "apps"), gateway: gatewayName, stale: !gatewayApps.isEmpty)
            }
        }
    }

    /// Turned off, signed in without apps in the plan, or not signed in: each has its own fix.
    /// An answer it couldn't read says so, rather than asking to sign in (`conn.blockUnread`).
    private func readAppsBlock() async {
        guard let backend = roster?.backendClient else { return }
        let profile = workspace?.bot.profileName
        do {
            if try await backend.appsTurnedOn(profile: profile) == false {
                appsBlock = .turnedOff
            } else if try await backend.signedInToNous(profile: profile) {
                appsBlock = .notIncluded
            } else {
                appsBlock = .signIn
            }
        } catch {
            appsBlock = .signIn
            appsError = .appsUnread(error, gateway: gatewayName)
        }
    }

    /// Turn On, for apps turned off in the gateway's config (`PUT /api/config`).
    func turnOnApps() async {
        guard let backend = roster?.backendClient else { return }
        busy.insert("apps")
        defer { busy.remove("apps") }
        do {
            try await backend.updateConfig(.object(["tools": .object(["connectors": .object(["enabled": .bool(true)])])]), profile: workspace?.bot.profileName)
        } catch {
            say(.appsTurnOn(error, gateway: gatewayName)) { await self.turnOnApps() }
        }
        await load()
    }

    private func loadServers(_ client: ConnectionsClient) async {
        do {
            gatewayServers = try await client.mcpServers()
            serversError = nil
            do {
                presets = try await client.mcpCatalog()
                presetsError = nil
            } catch {
                presetsError = .pluginList(error, what: String(localized: "the suggested MCP servers"), gateway: gatewayName, stale: !presets.isEmpty)
            }
        } catch {
            serversError = .pluginList(error, what: String(localized: "MCP servers"), gateway: gatewayName, stale: !gatewayServers.isEmpty)
        }
    }

    private func loadPlugins(_ client: ConnectionsClient) async {
        do {
            gatewayPlugins = try await client.plugins()
            pluginsError = nil
            pluginsDetailsError = nil
            do {
                catalogPlugins = try await client.catalogPlugins()
            } catch {
                pluginsDetailsError = .pluginList(error, what: String(localized: "the plugin catalog"), gateway: gatewayName, stale: true)
            }
            let toolsets: [String: [String]]
            let skills: [String]
            do {
                toolsets = try await client.toolsetTools()
                skills = try await client.skillNames()
            } catch {
                // Each plugin keeps the tools and skills it listed last.
                pluginsDetailsError = pluginsDetailsError
                    ?? .pluginList(error, what: String(localized: "what each plugin adds"), gateway: gatewayName, stale: true)
                return
            }
            var adds: [String: PluginAdds] = [:]
            for plugin in plugins where !plugin.isBundled {
                var tools = toolsets[plugin.key] ?? toolsets[plugin.name] ?? []
                if tools.isEmpty {
                    for server in plugin.servers { tools += toolsets["mcp-\(server.name)"] ?? toolsets[server.name] ?? [] }
                }
                let prefix = plugin.key + ":"
                adds[plugin.key] = PluginAdds(
                    tools: tools,
                    skills: skills.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
                )
            }
            pluginAdds = adds
        } catch {
            pluginsError = .pluginList(error, what: String(localized: "plugins"), gateway: gatewayName, stale: !gatewayPlugins.isEmpty)
        }
    }

    private func loadToolsets(_ client: ConnectionsClient) async {
        do {
            gatewayToolsets = try await client.toolsets()
            toolsetsError = nil
        } catch {
            toolsetsError = .pluginList(error, what: String(localized: "toolsets"), gateway: gatewayName, stale: !gatewayToolsets.isEmpty)
        }
        // Over REST: `toolsets.list` doesn't say which have their keys.
        if let backend = roster?.backendClient { await readKeys(backend) }
    }

    /// `hermes gateway restart` through Bot Mode, for a plugin that needs one to finish
    /// (`docs/errors.md` §11.3 `plugin.notes`). Running replies get a short time to finish, then
    /// stop. True when it restarted.
    func restartGateway() async -> Bool {
        guard let roster else {
            say(.appsNotConnected(gateway: gatewayName))
            return false
        }
        busy.insert("restart")
        defer { busy.remove("restart") }
        do {
            try await roster.restartGateway()
            // The restart writes the gateway's plist again without full priority (`docs/setup.md` §4.17).
            workspace?.setup.followRestart()
            return true
        } catch {
            say(.pluginRestart(error, gateway: gatewayName)) { await self.restartAgain() }
            return false
        }
    }

    /// Try Again on a restart that failed asks first while replies run, like every other
    /// Restart Gateway (`SetupCenter.confirmingRestart`). A second tap while the running replies
    /// are read, or while the warning is up, starts nothing more.
    private func restartAgain() async {
        guard !isConfirmingRestart, pendingRestart == nil else { return }
        guard let setup = workspace?.setup else {
            _ = await restartGateway()
            return
        }
        isConfirmingRestart = true
        defer { isConfirmingRestart = false }
        pendingRestart = await setup.confirmingRestart { _ = await self.restartGateway() }
    }

    /// Which toolsets still need a key. A failed read says so, rather than showing that none
    /// do (`docs/errors.md` §11.3 `tool.needsKey`).
    private func readKeys(_ backend: BackendClient) async {
        do {
            toolsetsWithoutKeys = try await backend.toolsetsWithoutKeys(profile: workspace?.bot.profileName)
            keysUnread = false
        } catch {
            keysUnread = true
        }
    }

    /// A toolset's providers and whether their keys are set, for Add a Key (`docs/setup.md` §4.5).
    func toolsetKeys(_ name: String) async throws -> ToolsetKeys {
        guard let backend = roster?.backendClient else { throw PluginFailure.notConnected(gateway: gatewayName) }
        return try await backend.toolsetKeys(name, profile: workspace?.bot.profileName)
    }

    /// Saves a toolset's keys on the gateway and makes `provider` the one it uses; then reads
    /// again which toolsets still need a key. The sheet has closed: the toolset stops asking for
    /// a key at once, and asks again with a note if the gateway refuses. The keys aren't kept.
    func saveToolsetKeys(_ name: String, provider: String, keys: [String: String]) async {
        guard let backend = roster?.backendClient else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        let wasMissing = toolsetsWithoutKeys.remove(name) != nil
        do {
            try await backend.saveToolsetKeys(name, provider: provider, keys: keys, profile: workspace?.bot.profileName)
        } catch {
            if wasMissing { toolsetsWithoutKeys.insert(name) }
            say(.toolsetKeySave(error, toolset: name, gateway: gatewayName))
        }
        await readKeys(backend)
    }

    /// A change the person made: shown at once through `changes`, sent with `work` (which takes
    /// the answer into the gateway's lists), then settled. A refusal puts it back and says so.
    private func change<Item: Identifiable & Sendable>(
        _ changes: ReferenceWritableKeyPath<AppsAndToolsModel, PendingChanges<Item>>, _ change: PendingChanges<Item>.Change,
        for id: Item.ID, refused title: String, _ work: (ConnectionsClient) async throws -> Void
    ) async where Item.ID: Sendable {
        guard let client else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        let token = self[keyPath: changes].begin(change, for: id)
        do {
            try await work(client)
        } catch {
            if self[keyPath: changes].isNewest(token, for: id) {
                say(.appsStep(error, headline: title, gateway: gatewayName, undone: true))
            }
        }
        self[keyPath: changes].settle(token, for: id)
    }

    /// Runs `work` against the gateway, marking `key` busy. A failure is said under `failed`,
    /// which names the step, with `retry` behind Try Again where the cause says to try again.
    private func perform(
        _ key: String, failed headline: String, retry: (@MainActor () async -> Void)? = nil,
        _ work: (ConnectionsClient) async throws -> Void
    ) async {
        guard let client else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            try await work(client)
        } catch {
            say(.appsStep(error, headline: headline, gateway: gatewayName), retry: retry)
        }
    }

    func isBusy(_ key: String) -> Bool { busy.contains(key) }

    // MARK: Apps

    /// Apps come through the person's Nous account: the gateway signs in by device code, the
    /// browser shows Nous's approval page, and the app polls until it's approved.
    func signInToNous() async {
        guard let roster else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        signingIn = "nous"
        defer { signingIn = nil }
        do {
            let profile = profileName
            let flow = try await roster.startProviderSignIn(provider: "nous", profile: profile)
            let browser = BrowserClosed()
            Task { @MainActor in
                _ = await BrowserSignIn.shared.open(flow.url)
                browser.at = .now
            }
            defer { BrowserSignIn.shared.cancel() }
            while true {
                try await Task.sleep(for: .seconds(max(flow.interval, 1)))
                let status = try await roster.pollProviderSignIn(provider: "nous", sessionID: flow.sessionID, profile: profile)
                if status == "approved" { break }
                if status != "pending" {
                    say(.signIn(.refused(status), to: "Nous", nous: true, gateway: gatewayName)) { await self.signInToNous() }
                    return
                }
                if let closed = browser.at, Date.now.timeIntervalSince(closed) > 6 {
                    say(.signIn(.cancelled, to: "Nous", nous: true, gateway: gatewayName)) { await self.signInToNous() }
                    return
                }
            }
            if let client { await loadApps(client) }
        } catch {
            say(.signIn(.failed(error), to: "Nous", nous: true, gateway: gatewayName)) { await self.signInToNous() }
        }
    }

    func app(_ slug: String) -> ConnectedApp? { apps.first { $0.id == slug } }

    func tools(of slug: String) -> [ConnectorTool] { toolLists[slug]?.tools ?? [] }

    /// Allowed by the policy and not turned off by the gateway's own config.
    func allows(_ tool: ConnectorTool, of slug: String) -> Bool {
        let gatewayOff = app(slug)?.row.gatewayDisabledTools.contains(tool.slug) ?? false
        if !gatewayOff, let choice = toolChanges.item(for: ToolChoice.id(tool.slug, of: slug)) { return choice.allowed }
        return !gatewayOff && (policy?.allows(tool: tool.slug, of: slug) ?? true)
    }

    /// Blocked above the person (organization or role), or by the gateway's config.
    func isLocked(_ tool: ConnectorTool, of slug: String) -> Bool {
        (app(slug)?.row.gatewayDisabledTools.contains(tool.slug) ?? false)
            || (policy?.lockedByOrganization(tool: tool.slug, of: slug) ?? false)
    }

    func allowedCount(of slug: String) -> Int {
        tools(of: slug).filter { allows($0, of: slug) }.count
    }

    /// The switch moves at once; the policy in the answer settles it.
    func setTool(_ tool: ConnectorTool, of slug: String, allowed: Bool) async {
        guard let policy else { return }
        let choice = ToolChoice(id: ToolChoice.id(tool.slug, of: slug), allowed: allowed)
        await change(\.toolChanges, .update(choice), for: choice.id,
                     refused: allowed ? String(localized: "Couldn't allow \(tool.name)") : String(localized: "Couldn't turn off \(tool.name)")) { client in
            self.policy = try await client.setPolicy(policy) { current in
                var disabled = current.memberDisabledTools(of: slug).filter { $0 != tool.slug }
                if !allowed { disabled.append(tool.slug) }
                return .tools(connector: slug, disabled: disabled)
            }
        }
    }

    func refreshTools(of slug: String) async {
        await perform("tools:\(slug)", failed: String(localized: "Couldn't refresh \(app(slug)?.name ?? slug)'s tools"),
                      retry: { await self.refreshTools(of: slug) }) { client in
            self.toolLists[slug] = try await client.tools(of: slug, refresh: true)
        }
    }

    /// Connects an app, another account (`alias`) or repairs one (`reconnect`), through the browser.
    func connect(_ slug: String, alias: String? = nil, reconnect account: ConnectorAccount? = nil) async {
        guard let client else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        let isNewApp = app(slug) == nil
        let name = app(slug)?.name ?? catalog.first { $0.slug == slug }?.name ?? slug
        let again: @MainActor () async -> Void = { await self.connect(slug, alias: alias, reconnect: account) }
        signingIn = slug
        defer { signingIn = nil }
        do {
            var operation = try await client.connect(slug, alias: alias, reconnect: account != nil, connectionID: account?.connectionID)
            if let url = operation.signInTarget?.connectURL {
                let back = await BrowserSignIn.shared.open(url)
                // Back through hermes://connections/done: Hermes reads the accounts now. Closed
                // early: it may still have finished, so look for a few seconds.
                try? await client.wake(back?.connectionDoneOperation ?? operation.opID)
                operation = try await follow(operation, with: client, patience: back == nil ? 4 : 30)
            }
            if operation.succeeded {
                if isNewApp { await turnOffDestructiveTools(of: slug, named: name, with: client) }
            } else if operation.isFinished {
                say(.signIn(.refused(operation.targets.first?.detail ?? ""), to: name, gateway: gatewayName), retry: again)
            } else {
                say(.signIn(.cancelled, to: name, gateway: gatewayName), retry: again)
            }
        } catch {
            say(.appsStep(error, headline: String(localized: "Couldn't connect \(name)"), gateway: gatewayName), retry: again)
        }
        await loadApps(client)
    }

    /// Polls the operation until it settles or `patience` seconds pass.
    private func follow(_ start: ConnectionOperation, with client: ConnectionsClient, patience: Int) async throws -> ConnectionOperation {
        var operation = start
        for _ in 0..<patience where !operation.isFinished {
            if let next = try await client.operationStatus(operation.opID) {
                operation = operation.merged(with: next)
            }
            if operation.isFinished { break }
            try await Task.sleep(for: .seconds(1))
        }
        return operation
    }

    /// A new app's destructive tools start off (`docs/connections.md` §3).
    private func turnOffDestructiveTools(of slug: String, named name: String, with client: ConnectionsClient) async {
        do {
            // A read that fails here would leave every destructive tool on, so it says so like the
            // write does rather than giving up quietly.
            let tools = try await client.tools(of: slug)
            let policy = try await client.policy()
            guard !policy.memberHasRule(for: slug) else { return }
            let destructive = tools.tools.filter { $0.facet == .destructive }.map(\.slug)
            guard !destructive.isEmpty else { return }
            self.policy = try await client.setPolicy(policy) { _ in .tools(connector: slug, disabled: destructive) }
        } catch {
            // The app is connected either way; say its destructive tools are still on, and keep
            // the policy the app had rather than forgetting it.
            say(.appsStep(error, headline: String(localized: "Couldn't turn off \(name)'s destructive tools"),
                          gateway: gatewayName),
                retry: { await self.turnOffDestructiveTools(of: slug, named: name, with: client) })
        }
    }

    /// The new name shows at once.
    func rename(_ account: ConnectorAccount, to alias: String) async {
        guard var app = app(account.connector) else { return }
        app.accounts = app.accounts.map { $0.id == account.id ? $0.renamed(alias) : $0 }
        await change(\.appChanges, .update(app), for: app.id, refused: String(localized: "Couldn't rename \(account.label)")) { client in
            _ = try await client.rename(account: account.connectionID, alias: alias)
            await self.loadApps(client)
        }
    }

    /// The account goes at once.
    func remove(_ account: ConnectorAccount) async {
        guard var app = app(account.connector) else { return }
        app.accounts.removeAll { $0.id == account.id }
        await change(\.appChanges, .update(app), for: app.id, refused: String(localized: "Couldn't remove \(account.label)")) { client in
            try await client.remove(account: account.connectionID)
            await self.loadApps(client)
        }
    }

    /// Removes every account of the app: it leaves the list at once.
    func disconnect(_ app: ConnectedApp) async {
        await change(\.appChanges, .remove, for: app.id, refused: String(localized: "Couldn't disconnect \(app.name)")) { client in
            for account in app.accounts { try await client.remove(account: account.connectionID) }
            self.gatewayApps.removeAll { $0.id == app.id }
            await self.loadApps(client)
        }
    }

    // MARK: MCP servers

    func server(_ name: String) -> McpServer? { servers.first { $0.name == name } }

    /// The switch moves at once; the server list read after settles it.
    func setServer(_ server: McpServer, enabled: Bool) async {
        var changed = server
        changed.enabled = enabled
        await change(\.serverChanges, .update(changed), for: server.id,
                     refused: enabled ? String(localized: "Couldn't turn on \(server.name)") : String(localized: "Couldn't turn off \(server.name)")) { client in
            // Every switch as shown, this one and any still on their way.
            try await client.setEnabledServers(self.servers.filter(\.enabled).map(\.name))
            if let index = self.gatewayServers.firstIndex(where: { $0.id == server.id }) { self.gatewayServers[index].enabled = enabled }
            try? await client.reloadMCP()
            await self.loadServers(client)
        }
    }

    func test(_ server: String) async {
        await perform("server:\(server)", failed: String(localized: "Couldn't test \(server)"),
                      retry: { await self.test(server) }) { client in
            self.serverTests[server] = try await client.testServer(server)
            await self.loadServers(client)
        }
    }

    /// A failed server says why only when tested: the status call carries no reason.
    func testIfFailed(_ server: McpServer) async {
        guard server.status == .failed, serverTests[server.name] == nil else { return }
        await test(server.name)
    }

    /// Writes a key, tests the server again and reloads open chats. The value isn't kept.
    func setKey(_ value: String, for server: McpServer, envVar: String?) async {
        await perform("server:\(server.name)", failed: String(localized: "Couldn't save the key for \(server.name)")) { client in
            try await client.setAPIKey(server: server.name, value: value, envVar: envVar)
            self.serverTests[server.name] = try await client.testServer(server.name)
            try? await client.reloadMCP()
            await self.loadServers(client)
        }
    }

    /// The server leaves the list at once.
    func remove(_ server: McpServer) async {
        await change(\.serverChanges, .remove, for: server.id, refused: String(localized: "Couldn't remove \(server.name)")) { client in
            try await client.removeServer(server.name)
            self.gatewayServers.removeAll { $0.id == server.id }
            self.serverTests[server.name] = nil
            try? await client.reloadMCP()
            await self.loadServers(client)
        }
    }

    /// Signs an OAuth server in: the browser opens Hermes's `auth_url`, which returns to the
    /// gateway, so the app polls and closes the browser when Hermes has the tokens. If the person
    /// closes the browser first, it keeps looking for a few seconds (they may have finished).
    func signIn(_ server: String) async -> Bool {
        guard let client else {
            say(.appsNotConnected(gateway: gatewayName))
            return false
        }
        let again: @MainActor () async -> Void = { _ = await self.signIn(server) }
        signingIn = server
        defer { signingIn = nil }
        do {
            let flow = try await client.startOAuth(server: server)
            let browser = BrowserClosed()
            Task { @MainActor in
                _ = await BrowserSignIn.shared.open(flow.authURL)
                browser.at = .now
            }
            defer { BrowserSignIn.shared.cancel() }
            while true {
                try await Task.sleep(for: .seconds(1))
                switch try await client.pollOAuth(server: server, flow: flow.sessionID) {
                case .pending:
                    if let closed = browser.at, Date.now.timeIntervalSince(closed) > 4 {
                        try? await client.cancelOAuth(server: server, flow: flow.sessionID)
                        say(.signIn(.cancelled, to: server, gateway: gatewayName), retry: again)
                        return false
                    }
                case .approved:
                    try? await client.reloadMCP()
                    serverTests[server] = try? await client.testServer(server)
                    await loadServers(client)
                    return true
                case .failed(let reason):
                    say(.signIn(.refused(reason), to: server, gateway: gatewayName), retry: again)
                    return false
                }
            }
        } catch {
            say(.signIn(.failed(error), to: server, gateway: gatewayName), retry: again)
            return false
        }
    }

    // MARK: Adding an MCP server

    /// Adds the server (once) and writes its keys, then tests it: the sheet's ✓ waits for a pass.
    /// Returns the test, or `nil` when the add itself failed (the reason is in `addProblem`, which
    /// the sheet shows above its fields, keeping what was typed).
    func addAndTest(name: String, preset: String?, config: [String: JSONValue]?, keys: [String: String], alreadyAdded: Bool) async -> McpTestResult? {
        guard let client else {
            addProblem = .appsNotConnected(gateway: gatewayName)
            return nil
        }
        busy.insert("add")
        defer { busy.remove("add") }
        addProblem = nil
        do {
            if !alreadyAdded {
                try await client.addServer(name: name, preset: preset, config: config)
            }
            for (env, value) in keys where !value.isEmpty {
                try await client.setAPIKey(server: name, value: value, envVar: env)
            }
            let result = try await client.testServer(name)
            serverTests[name] = result
            return result
        } catch {
            addProblem = .appsStep(error, headline: String(localized: "Couldn't add \(name)"), gateway: gatewayName)
            AccessibilityNotification.Announcement(Self.spoken(addProblem)).post()
            return nil
        }
    }

    /// ✓: open chats pick the new server up.
    func finishAdding() async {
        guard let client else { return }
        try? await client.reloadMCP()
        await loadServers(client)
    }

    /// Cancel after a test added it: the server goes again.
    func abandon(_ name: String) async {
        guard let client else { return }
        do {
            try await client.removeServer(name)
        } catch {
            // The test added it, so a Cancel that couldn't take it out again leaves it listed: say so.
            say(.appsStep(error, headline: String(localized: "Couldn't remove \(name)"), gateway: gatewayName),
                retry: { await self.abandon(name) })
        }
        serverTests[name] = nil
        await loadServers(client)
    }

    // MARK: Plugins

    func plugin(_ key: String) -> HermesPlugin? { plugins.first { $0.key == key } }

    /// The switch moves at once; the plugin list read after settles it.
    func setPlugin(_ plugin: HermesPlugin, enabled: Bool) async {
        var changed = plugin
        changed.status = enabled ? "enabled" : "not enabled"
        await change(\.pluginChanges, .update(changed), for: plugin.id,
                     refused: enabled ? String(localized: "Couldn't turn on \(plugin.name)") : String(localized: "Couldn't turn off \(plugin.name)")) { client in
            let result = try await client.togglePlugin(plugin.key, enable: enabled)
            if try self.wentThrough(result, enabled ? .turnOn : .turnOff, plugin: plugin.name) {
                if let index = self.gatewayPlugins.firstIndex(where: { $0.id == plugin.id }) { self.gatewayPlugins[index].status = changed.status }
                self.show(result, for: plugin.name)
            }
            await self.loadPlugins(client)
        }
    }

    func install(catalogName: String, title: String) async {
        await perform("install:\(catalogName)", failed: String(localized: "Couldn't install \(title)"),
                      retry: { await self.install(catalogName: catalogName, title: title) }) { client in
            let result = try await client.installPlugin(catalogName: catalogName)
            if let problem = result.problem(.install, plugin: title, gateway: self.gatewayName) { self.say(problem) }
            self.show(result, for: title, always: true)
            await self.loadPlugins(client)
            try? await client.reloadMCP()
            await self.loadServers(client)
        }
    }

    /// Installs from a Git repository. A failure shows inside the sheet (`gitProblem`), which
    /// stays open with what was typed; an alert would sit behind it.
    func install(repo: String, ref: String?) async -> Bool {
        guard let client else {
            gitProblem = .appsNotConnected(gateway: gatewayName)
            return false
        }
        busy.insert("install:git")
        defer { busy.remove("install:git") }
        gitProblem = nil
        do {
            let result = try await client.installPlugin(repo: repo, ref: ref)
            gitProblem = result.problem(.install, plugin: repo, gateway: gatewayName)
            show(result, for: result.plugin?.name ?? repo, always: true)
            await loadPlugins(client)
        } catch {
            gitProblem = .appsStep(error, headline: String(localized: "Couldn't install \(repo)"), gateway: gatewayName)
        }
        if let gitProblem { AccessibilityNotification.Announcement(Self.spoken(gitProblem)).post() }
        return gitProblem == nil
    }

    /// Updates; an update that asks for more access waits on the consent card.
    func update(_ plugin: HermesPlugin, accept: Bool = false) async {
        await perform("plugin:\(plugin.key)", failed: String(localized: "Couldn't update \(plugin.name)"),
                      retry: { await self.update(plugin, accept: accept) }) { client in
            let result = try await client.updatePlugin(plugin.key, acceptCapabilities: accept)
            if result.consentRequired {
                self.consent = UpdateConsent(plugin: plugin, lines: result.deltaLines)
                return
            }
            self.consent = nil
            if let failure = result.failure {
                self.say(failure.kind == .refused ? .pluginUpdateRefused(result.error, plugin: plugin.name)
                         : .pluginStep(failure.doing(.update), plugin: plugin.name, gateway: self.gatewayName))
            }
            self.show(result, for: plugin.name)
            await self.loadPlugins(client)
        }
    }

    /// The plugin leaves the list at once.
    func remove(_ plugin: HermesPlugin) async {
        await change(\.pluginChanges, .remove, for: plugin.id, refused: String(localized: "Couldn't remove \(plugin.name)")) { client in
            let result = try await client.removePlugin(plugin.key)
            if try self.wentThrough(result, .remove, plugin: plugin.name) { self.gatewayPlugins.removeAll { $0.id == plugin.id } }
            await self.loadPlugins(client)
            try? await client.reloadMCP()
            await self.loadServers(client)
        }
    }

    /// The setting shows its new value at once; a refusal puts the old one back in its field.
    func saveSettings(_ plugin: HermesPlugin, values: [String: JSONValue]) async {
        let changed = plugin.withValues(values)
        await change(\.pluginChanges, .update(changed), for: plugin.id, refused: String(localized: "Couldn't change \(plugin.name)'s settings")) { client in
            let result = try await client.savePluginSettings(plugin.key, values: values)
            if try self.wentThrough(result, .change, plugin: plugin.name),
               let index = self.gatewayPlugins.firstIndex(where: { $0.id == plugin.id }) {
                self.gatewayPlugins[index] = changed
            }
            await self.loadPlugins(client)
        }
    }

    /// A secret setting goes to the gateway's `.env` (`PUT /api/env`); the app keeps nothing.
    func saveSecret(_ value: String, env: String, for plugin: HermesPlugin) async {
        guard let roster else {
            say(.appsNotConnected(gateway: gatewayName))
            return
        }
        busy.insert("plugin:\(plugin.key)")
        defer { busy.remove("plugin:\(plugin.key)") }
        do {
            try await roster.setEnv(key: env, value: value, profile: profileName)
            if let client { await loadPlugins(client) }
        } catch {
            say(.pluginSecret(error, key: env, gateway: gatewayName))
        }
    }

    /// A step that didn't go through, queued for the alert as its row in `docs/errors.md` §11
    /// words it: what didn't happen, then why. `retry` runs the step again from Try Again or
    /// Check Again, which show only where the row offers them.
    func say(_ problem: Problem, retry: (@MainActor () async -> Void)? = nil) {
        let asks = problem.actions.contains(.tryAgain) || problem.actions.contains(.checkAgain)
        notes.append(AppsNote(problem: problem, retry: asks ? retry : nil))
        AccessibilityNotification.Announcement(Self.spoken(problem)).post()
    }

    /// A link's catalog plugin opens its review, which is the consent (`docs/plugins.md` §5):
    /// the link never installs. One the catalog hasn't got says so (`plugin.notInCatalog`), with
    /// Check Again to look it up again.
    func openReview(ofCatalogPlugin name: String) async {
        let found = await workspace?.pluginHub.lookUp(name)
        guard !Task.isCancelled else { return }
        if let found {
            route = .review(.catalog(found))
        } else if let problem = workspace?.pluginHub.lookUpProblems[name] {
            // Hermes couldn't be asked, which isn't the same as the catalog not having it.
            say(problem) { await self.openReview(ofCatalogPlugin: name) }
        } else {
            say(.notInCatalog(name)) { await self.openReview(ofCatalogPlugin: name) }
        }
    }

    /// The alert has closed on the note it showed; the next one, if any, shows.
    func dismissNote(_ note: AppsNote) {
        notes.removeAll { $0.id == note.id }
    }

    private static func spoken(_ problem: Problem?) -> String {
        guard let problem else { return "" }
        return [problem.message, problem.cause].compactMap { $0 }.joined(separator: " ")
    }

    /// One rule for a step's answer on every plugin page (`docs/errors.md` §11.3
    /// `plugin.manageIgnored`): a refusal throws, so the change goes back with Hermes's words; a
    /// missing `ok` is said as unknown and claims neither, and the list read after settles it.
    private func wentThrough(_ result: PluginActionResult, _ verb: Problem.PluginVerb, plugin: String) throws -> Bool {
        guard let failure = result.failure else { return true }
        if failure.kind == .refused { throw failure.doing(verb) }
        say(.pluginStep(failure.doing(verb), plugin: plugin, gateway: gatewayName))
        return false
    }

    /// Notes only for a step that went through; one that didn't shows only its problem.
    private func show(_ result: PluginActionResult, for name: String, always: Bool = false) {
        if result.showsNotes(always: always) {
            pluginNotes = PluginNotes(pluginName: name, result: result)
        }
    }

    // MARK: Built-in

    /// The switch moves at once; the toolset list read after settles it.
    func setToolset(_ toolset: BuiltInToolset, enabled: Bool) async {
        var changed = toolset
        changed.enabled = enabled
        await change(\.toolsetChanges, .update(changed), for: toolset.id,
                     refused: enabled ? String(localized: "Couldn't turn on \(toolset.name)") : String(localized: "Couldn't turn off \(toolset.name)")) { client in
            try await client.setToolsets([toolset.name], enabled: enabled)
            if let index = self.gatewayToolsets.firstIndex(where: { $0.id == toolset.id }) { self.gatewayToolsets[index].enabled = enabled }
            await self.loadToolsets(client)
        }
    }
}

/// A tool switch on its way to the policy (`setTool`).
nonisolated struct ToolChoice: Identifiable, Sendable {
    var id: String
    var allowed: Bool

    static func id(_ tool: String, of app: String) -> String { "\(app)/\(tool)" }
}

/// A step in Apps & Tools that didn't go through, as the alert says it.
struct AppsNote: Identifiable {
    let id = UUID()
    let problem: Problem
    /// The step again, behind Try Again.
    let retry: (@MainActor () async -> Void)?
}

/// When the person closed the sign-in browser, if they did.
@MainActor
private final class BrowserClosed {
    var at: Date?
}
