import Foundation
import HermesKit
import Observation
import os

/// Apps and Tools → Plugins on one gateway: the hub (`docs/plugins.md` §4). It reads the catalog
/// feed (display only), the gateway's machine (`GET /api/system/stats`), what's offered and what the
/// person answered (Not Now, Hidden, what this device has seen), and installs catalog plugins into
/// the profiles the person picked, the root first. The app's own plugins are `AppPluginsModel`'s;
/// installed rows and catalog updates are `AppsAndToolsModel`'s.
@MainActor
@Observable
final class PluginHubModel {
    /// A catalog install the person started: one profile at a time, the root first.
    struct Run: Equatable {
        let name: String
        let profiles: [String]
        /// The profile being installed into, by index; nil once it's done.
        var current: Int?
        /// Profiles where the install didn't go through, and why (`docs/errors.md` §11.1).
        var failures: [String: PluginFailure] = [:]
        /// The root's answer (or the first profile's), for the result screen.
        var result: PluginActionResult?

        var isDone: Bool { current == nil }
    }

    @ObservationIgnored weak var workspace: BotWorkspace?
    private let gatewayID: UUID
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "plugins")

    private(set) var catalog: PluginCatalog?
    /// The feed was asked for at least once (nil catalog after that: it couldn't be read).
    private(set) var catalogChecked = false
    /// Why the feed couldn't be read, when it couldn't (`docs/errors.md` §11 plugin.catalogUnread).
    private(set) var catalogFailure: PluginCatalogFailure?
    private(set) var checkingCatalog = false
    private(set) var system: GatewaySystem?
    /// The gateway's system couldn't be read, so suggestions can't be checked against it
    /// (`docs/errors.md` §15.4 `plugin.hubUnread`).
    private(set) var systemProblem: Problem?
    /// A catalog entry's state on the gateway couldn't be read, by name.
    private(set) var presenceProblems: [String: Problem] = [:]
    /// The gateway couldn't be asked whether a name is in the catalog, by name: never shown as
    /// "Not in the Catalog".
    private(set) var lookUpProblems: [String: Problem] = [:]
    /// From 10 s without Bot Mode during an install, what the bar says it's waiting for
    /// (`docs/errors.md` §11 plugin.socketWait).
    private(set) var installWait: String?
    @ObservationIgnored private var installWatch: Task<Void, Never>?
    /// `answers.hidden` mirrors the names `hiddenStore` keeps hidden now (`docs/plugins.md` §9.3).
    private(set) var answers: PluginAnswers
    private(set) var runs: [String: Run] = [:]
    /// Catalog entries' state on the gateway, for their reviews.
    private(set) var presence: [String: CatalogPresence] = [:]
    /// Catalog names that are new here, as of when the hub opened.
    private(set) var newNames: [String] = []

    init(workspace: BotWorkspace) {
        self.workspace = workspace
        gatewayID = workspace.id
        var answers = (UserDefaults.standard.data(forKey: "plugins.answers.\(workspace.id.uuidString)"))
            .flatMap { try? JSONDecoder().decode(PluginAnswers.self, from: $0) } ?? PluginAnswers()
        let list = Self.hiddenStore.suggestions(for: HiddenSuggestionsGateway(deviceID: workspace.id.uuidString))
        answers.hidden = list.hidden
        self.answers = answers
        observeHidden()
    }

    // MARK: Where things come from

    /// The feed, cached on this device for every gateway. Debug builds can point it at the mock
    /// (`-HERMES_PLUGIN_CATALOG_URL`), so tests never reach the network.
    static let catalogStore: PluginCatalogStore = {
        let url = DebugFlags.pluginCatalogURL ?? PluginCatalogStore.feed
        let file = HermesStorage.cachesRoot.appending(path: url == PluginCatalogStore.feed ? "plugin-catalog.json" : "plugin-catalog-debug.json")
        // One of two sessions that follow redirects to another server (`docs/architecture.md`): the
        // feed's published address answers 301 to where its docs are hosted (github.io). It's a
        // fixed public file, carries no key and names nothing the person typed.
        let session = URLSession(configuration: .ephemeral)
        return PluginCatalogStore(url: url, cacheFile: file) { url in
            let (data, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else { throw PluginCatalogFailure.status(status) }
            return data
        }
    }()

    /// Hidden names stay on this device in builds without iCloud key-value storage
    /// (`HermesICloudKeyValueSync` in Info.plist); with it, every device merges its list
    /// (`docs/plugins.md` §9.3).
    static let hiddenStore: any HiddenSuggestionStore = syncsHidden ? CloudHiddenSuggestions() : LocalHiddenSuggestions()

    static var syncsHidden: Bool {
        HiddenSuggestionsSync.entitled(infoValue: Bundle.main.object(forInfoDictionaryKey: "HermesICloudKeyValueSync"))
    }

    /// This device's id for the gateway, and, when they sync, the key every device shares for it:
    /// the gateway's machine, which each device reads the same.
    private var hiddenGateway: HiddenSuggestionsGateway {
        let shared = Self.syncsHidden ? system.flatMap { HiddenSuggestionKey.shared(hostname: $0.hostname) } : nil
        return HiddenSuggestionsGateway(deviceID: gatewayID.uuidString, sharedKey: shared)
    }

    /// At launch and on coming back to the front: iCloud brings what other devices changed
    /// meanwhile, and `didChangeExternallyNotification` merges it.
    static func syncHidden() {
        (hiddenStore as? CloudHiddenSuggestions)?.synchronize()
    }

    /// Another device hid or showed a plugin: Suggested follows.
    private func observeHidden() {
        Self.hiddenStore.observe(hiddenGateway) { [weak self] list in self?.applyHidden(list) }
    }

    private func applyHidden(_ list: HiddenSuggestions) {
        if answers.hidden != list.hidden { answers.hidden = list.hidden }
    }

    private var roster: BotRoster? { workspace?.roster }
    var needsBotMode: Bool { roster == nil }
    var isOnline: Bool { roster?.isConnected ?? false }
    var gatewayName: String { workspace?.bot.name ?? "" }
    private var tools: AppsAndToolsModel? { workspace?.appsAndTools }
    private var appPlugins: AppPluginsModel? { workspace?.plugins }

    /// Reads the feed and the gateway's machine; the hub calls it when it appears.
    func load() async {
        async let feed = Self.catalogStore.catalog()
        if system == nil, let backend = roster?.backendClient, isOnline {
            do {
                system = try await backend.system()
                systemProblem = nil
            } catch {
                Self.log.error("plugins: system read failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
                systemProblem = .pluginHubUnread(
                    error, what: String(localized: "\(gatewayName)’s system"), gateway: gatewayName,
                    fallback: String(localized: "Suggestions aren’t checked against its system or Hermes version until then."))
            }
            if Self.syncsHidden, system != nil {
                applyHidden(Self.hiddenStore.suggestions(for: hiddenGateway))
                observeHidden()
            }
        }
        catalog = await feed
        catalogFailure = await Self.catalogStore.failure
        catalogChecked = true
        if let catalog { newNames = answers.unseen(in: catalog.entries.map(\.name)); save() }
    }

    /// Check Again on the catalog's footer: asks the feed now, even within the minute after a
    /// failure.
    func checkCatalogAgain() async {
        guard !checkingCatalog else { return }
        checkingCatalog = true
        defer { checkingCatalog = false }
        let fresh = await Self.catalogStore.catalog(refresh: true)
        catalogFailure = await Self.catalogStore.failure
        if let fresh {
            catalog = fresh
            newNames = answers.unseen(in: fresh.entries.map(\.name))
            save()
        }
    }

    /// The hub went away: what it showed as new has been seen.
    func hubClosed() {
        guard !newNames.isEmpty else { return }
        answers.markSeen(newNames)
        save()
    }

    // MARK: Offers

    /// Suggested (`docs/plugins.md` §3.2): the app's plugins first, then Hermes's curated ones,
    /// five at most.
    var suggestions: [PluginSuggestion] {
        let survey = appPlugins?.survey
        let app = AppPlugin.all.map { plugin -> (plugin: AppPlugin, presence: AppPluginPresence?) in
            (plugin, survey.map { AppPluginPresence($0.entries(for: plugin)) })
        }
        return PluginOffers.suggested(
            app: app, curated: tools?.catalogPlugins ?? [], installed: tools?.plugins ?? [], catalog: catalog,
            gatewayOS: system?.os, hermesVersion: system?.hermesVersion, hidden: Set(answers.hidden.keys)
        )
    }

    /// The app's plugins whose pin adds access, waiting on the consent card.
    var heldAppUpdates: [AppPlugin] {
        let held = appPlugins?.heldUpdates ?? [:]
        return AppPlugin.all.filter { held[$0] != nil }
    }

    /// Catalog plugins with a newer reviewed commit.
    var catalogUpdates: [HermesPlugin] {
        (tools?.installedPlugins ?? []).filter { $0.updateAvailable && !isAppPlugin($0) }
    }

    var updateCount: Int { heldAppUpdates.count + catalogUpdates.count }

    /// Installed plugins (not Hermes's own bundled ones), the app's included.
    var installed: [HermesPlugin] { tools?.installedPlugins ?? [] }

    func isAppPlugin(_ plugin: HermesPlugin) -> Bool { AppPlugin.named(plugin.key) != nil || AppPlugin.named(plugin.name) != nil }

    /// New in the Catalog: entries this device hasn't shown for this gateway, not installed.
    var newEntries: [PluginCatalogEntry] {
        let installed = Set(installed.compactMap(\.catalogName))
        return newNames.compactMap { catalog?.entry(named: $0) }.filter { !installed.contains($0.name) }
    }

    /// "· 2 suggested" for the Settings row: plain text, never a badge.
    var suggestedCount: Int { needsBotMode ? 0 : suggestions.count }

    // MARK: Rows

    /// Why an installed plugin was pulled from the catalog, and when.
    func pulled(_ plugin: HermesPlugin) -> PluginCatalog.Removal? {
        catalog?.removal(name: plugin.name, catalogName: plugin.catalogName)
    }

    /// Secret keys its manifest says it needs that aren't set.
    func missingKeys(_ plugin: HermesPlugin) -> [PluginSettingField] {
        plugin.settings.filter { $0.kind == .secret && $0.required && !$0.hasValue }
    }

    /// Why a catalog entry can't install here, or nil.
    func unavailable(_ entry: PluginCatalogEntry) -> String? {
        if needsBotMode { return String(localized: "Needs Bot Mode") }
        let state = presence[entry.name]
        return PluginOffers.unavailable(entry, gateway: gatewayName, gatewayOS: system?.os, hermesVersion: system?.hermesVersion,
                                        appState: state?.state, sentence: state?.sentence)
    }

    /// An installed catalog plugin with this name.
    func installedRow(catalogName name: String) -> HermesPlugin? {
        installed.first { $0.catalogName == name || $0.key == name }
    }

    // MARK: Answers

    // Each tap starts from the store's list, so every mark that has reached this device is in it
    // and the tap is dated after them (`docs/plugins.md` §9.3).
    func hide(_ name: String) {
        var list = Self.hiddenStore.suggestions(for: hiddenGateway)
        list.hide(name)
        applyHidden(Self.hiddenStore.save(list, for: hiddenGateway))
    }

    func showAgain(_ name: String) {
        var list = Self.hiddenStore.suggestions(for: hiddenGateway)
        list.showAgain(name)
        applyHidden(Self.hiddenStore.save(list, for: hiddenGateway))
    }

    func notNow(_ name: String, at moment: AppPlugin.Moment) {
        answers.notNow(name, at: moment.rawValue)
        save()
    }

    /// Whether `moment` may offer `plugin` (never hidden; a Not Now comes back once after 14 days).
    func mayOffer(_ name: String, at moment: AppPlugin.Moment) -> Bool {
        answers.mayOffer(name, at: moment.rawValue)
    }

    func offered(_ name: String, at moment: AppPlugin.Moment) {
        answers.offered(name, at: moment.rawValue)
        save()
    }

    private func save() {
        var stored = answers
        stored.hidden = [:]
        if let data = try? JSONEncoder().encode(stored) {
            UserDefaults.standard.set(data, forKey: "plugins.answers.\(gatewayID.uuidString)")
        }
    }

    func forget() {
        answers = PluginAnswers()
        newNames = []
        UserDefaults.standard.removeObject(forKey: "plugins.answers.\(gatewayID.uuidString)")
        // This device's copy only: the person's other devices may still use the gateway.
        Self.hiddenStore.forget(hiddenGateway)
    }

    /// Entries known only from `plugins.catalog.lookup`, when the feed can't be read.
    private(set) var lookedUp: [String: PluginCatalogEntry] = [:]

    /// A catalog entry by name: from the feed, or from the gateway's lookup.
    func entry(named name: String) -> PluginCatalogEntry? {
        catalog?.entry(named: name) ?? lookedUp[name]
    }

    /// `hermesapp://plugin/install?catalog=<name>` and a feed that couldn't be read: the gateway
    /// says whether the name is in the catalog it uses. Returns the canonical name, or nil.
    func lookUp(_ name: String) async -> String? {
        if catalog == nil, !catalogChecked { await load() }
        if let known = catalog?.entry(named: name) { return known.name }
        lookUpProblems[name] = nil
        guard let client = client(profile: nil) else { return nil }
        let answer: PluginLookup
        do {
            answer = try await client.lookupPlugin(name)
        } catch {
            lookUpProblems[name] = .catalogLookUp(error, name: name, gateway: gatewayName)
            return nil
        }
        guard case .found(let found, let repo) = answer else { return nil }
        if catalog?.entry(named: found) == nil {
            lookedUp[found] = PluginCatalogEntry(name: found, title: found, repo: repo, capabilitiesKnown: false)
        }
        return found
    }

    // MARK: Presence

    /// The entry's app on the gateway and the catalog's disclosure, for its review.
    func readPresence(_ name: String) async {
        guard let client = client(profile: nil) else { return }
        do {
            presenceProblems[name] = nil
            if let row = try await client.presence(of: [name]).first { presence[name] = row }
        } catch let error as GatewayRPCError where error.code == -32601 {
            // A Hermes without the presence action: there's nothing to check, which isn't a failure.
            return
        } catch {
            presenceProblems[name] = .pluginHubUnread(
                error, what: String(localized: "\(name) on \(gatewayName)"), gateway: gatewayName,
                fallback: String(localized: "Whether its app is there isn’t shown until then."))
        }
    }

    // MARK: Installing

    /// Profiles to offer in Installs Into: Hermes, then each Bot.
    var profiles: [String] { AppPluginsModel.profiles(roster?.profiles.map(\.name) ?? []) }

    func title(of profile: String) -> String { appPlugins?.title(of: profile) ?? profile }

    func isInstalling(_ name: String) -> Bool { runs[name].map { !$0.isDone } ?? false }

    /// Installs a catalog plugin by its catalog name (so the gateway's pin and kill list apply)
    /// into each chosen profile, the root first. The person's tap is the dependency consent.
    func install(_ entry: PluginCatalogEntry, into chosen: [String]) async {
        guard isOnline, !isInstalling(entry.name) else { return }
        let ordered = chosen.sorted { ($0 == "default" ? 0 : 1, profiles.firstIndex(of: $0) ?? 0) < ($1 == "default" ? 0 : 1, profiles.firstIndex(of: $1) ?? 0) }
        var run = Run(name: entry.name, profiles: ordered, current: 0)
        runs[entry.name] = run
        watchConnection()
        defer { stopWatchingConnection() }
        for (index, profile) in ordered.enumerated() {
            run.current = index
            runs[entry.name] = run
            // A missing connection is a lost one, never Hermes's refusal (`plugin.notConnectedWrap`).
            guard let client = client(profile: profile) else {
                run.failures[profile] = .notConnected(gateway: gatewayName)
                continue
            }
            do {
                let result = try await client.installPlugin(catalogName: entry.name)
                if let failure = result.failure {
                    run.failures[profile] = failure
                } else if run.result == nil || profile == "default" {
                    run.result = result
                }
            } catch {
                run.failures[profile] = .of(error, gateway: gatewayName)
            }
        }
        run.current = nil
        runs[entry.name] = run
        Self.log.notice("plugins: catalog install into \(ordered.count, privacy: .public) profiles, \(run.failures.count, privacy: .public) failed")
        await tools?.load()
    }

    func clearRun(_ name: String) { runs[name] = nil }

    /// One card per profile the install didn't go through in, in order. A failure only in Hermes
    /// reads as the plugin's (`plugin` names it); with Bots, each names where it failed.
    func problems(of run: Run, plugin: String) -> [(profile: String, problem: Problem)] {
        let sorted = run.failures.sorted { $0.key < $1.key }
        if sorted.count == 1, let only = sorted.first, only.key == "default", run.profiles == ["default"] {
            return [(only.key, Problem.pluginStep(only.value, plugin: plugin, gateway: gatewayName))]
        }
        return sorted.map { profile, failure in
            (profile, Problem.pluginStep(failure, plugin: String(localized: "it in \(title(of: profile))"),
                                         gateway: gatewayName, inProfile: true))
        }
    }

    /// While an install runs: from 10 s without Bot Mode the bar says so, and from 30 s why.
    private func watchConnection() {
        installWatch?.cancel()
        installWatch = Task { [weak self] in
            var wait = PluginConnectionWait()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                wait.tick(online: self.isOnline)
                let line = wait.line(gateway: self.gatewayName, cause: self.roster?.state.problem.map(Problem.shortCause(of:)))
                if self.installWait != line { self.installWait = line }
            }
        }
    }

    private func stopWatchingConnection() {
        installWatch?.cancel()
        installWatch = nil
        installWait = nil
    }

    /// Keys a plugin still needs: each written once with `PUT /api/env` into every profile it went
    /// into, then `reload.env`. The values are never kept, logged or read back. Throws when a key
    /// didn't save; returns `plugin.envReload` when they saved but Hermes didn't reload them.
    func saveKeys(_ values: [String: String], into profiles: [String]) async throws -> Problem? {
        guard let roster else { throw GatewaySocket.Failure.notConnected }
        for (env, value) in values where !value.isEmpty {
            for profile in profiles {
                try await roster.setEnv(key: env, value: value, profile: profile == "default" ? nil : profile)
            }
        }
        let problem = await reloadKeys()
        await tools?.load()
        return problem
    }

    /// Asks Hermes to reload its keys; Try Again on `plugin.envReload` runs it alone.
    func reloadKeys() async -> Problem? {
        guard let client = client(profile: nil) else { return .keysNotReloaded(GatewaySocket.Failure.notConnected, gateway: gatewayName) }
        do {
            try await client.reloadEnv()
            return nil
        } catch {
            return .keysNotReloaded(error, gateway: gatewayName)
        }
    }

    private func client(profile: String?) -> ConnectionsClient? {
        guard let roster, roster.isConnected else { return nil }
        return ConnectionsClient(profile: profile) { [weak roster] method, params in
            guard let roster else { throw GatewaySocket.Failure.notConnected }
            return try await roster.request(method, params, timeout: .seconds(180))
        }
    }
}
