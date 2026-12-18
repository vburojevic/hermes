import Foundation
import HermesKit
import Observation
import WebKit
#if os(macOS)
import AppKit
#else
import BackgroundTasks
import UIKit
#endif

/// App-wide state: the configured bots, which gateway each window shows, and the one used last.
@MainActor
@Observable
final class AppModel {
    private(set) var bots: [BotConfiguration] = []
    /// One per gateway. Only the one shown at launch is built before the first frame
    /// (`docs/architecture.md`, Keeping it fast).
    let workspaces = Workspaces()
    /// Which gateway each window shows (`docs/connecting-and-voice.md` §8).
    private(set) var windows = WindowGateways()
    /// The gateway used last: the one app-wide places use (Settings, Talk, the menu bar extra,
    /// notifications). Each window shows its own (`gatewayID(in:)`).
    var selectedBotID: UUID? { windows.lastUsed }
    /// A problem reading or writing local configuration.
    var storageError: String?


    @ObservationIgnored private let store: BotStore
    /// When the app last went to the background: coming back after a real absence starts the
    /// connections afresh (`recycleConnections`).
    @ObservationIgnored private var backgroundedAt: Date?
    /// When the app last came to the front, so several windows becoming active at once start
    /// things once (`didBecomeActive`).
    @ObservationIgnored private var lastActivated: ContinuousClock.Instant?
    /// The app coming and going (front, back, the Mac's sleep and wake): a return's flush of the
    /// connections stays owed until it ends, and gives up only when the app leaves again.
    @ObservationIgnored private var activations = ActivationLedger()
    /// Removed gateways' web data, deleted at launch once no web view can use it.
    @ObservationIgnored private let retiredWebStores = RetiredWebStores()
    @ObservationIgnored private var webStoreSweep: Task<Void, Never>?

    init(store: BotStore = .standard(identities: AppModel.certificateStore)) {
        self.store = store
        BotFace.measureShapesEarly()
        #if DEBUG
        // The mock mTLS proxy's throwaway CA, trusted by this process alone (docs/development.md).
        if let path = UserDefaults.standard.string(forKey: "HERMES_TRUST_CA") { DebugTrust.trust(certificateAt: path) }
        #endif
        #if os(iOS)
        DeviceCamera.warm()
        #endif
        do {
            bots = try store.load()
        } catch {
            storageError = error.localizedDescription
        }
        let saved = UserDefaults.standard.string(forKey: PreferenceKey.selectedBot).flatMap(UUID.init(uuidString:))
        let shown = bots.first { $0.id == saved }?.id ?? bots.first?.id
        workspaces.builder = { [weak self] id in self?.makeWorkspace(id) }
        // Only the gateway the window opens on is built before the first frame: each one reads
        // its secrets and caches. The others wait for the first frame, or for whatever asks first.
        for bot in bots { workspaces.wait(for: bot.id) }
        if let shown { _ = workspaces[shown] }
        windows = WindowGateways(lastUsed: shown)
        sweepRetiredWebStores()
        // Already-saved gateways must never replay the first-pairing Bot arrival encore on launch
        // or reconnect (`docs/onboarding.md` §3.1).
        PairingArrivalStore.shared.markConsumed(bots.map(\.id))
        #if DEBUG
        bootstrapFromEnvironment()
        PairingArrivalStore.shared.markConsumed(bots.map(\.id))
        LaunchTrace.mark("model ready (\(bots.count) gateways)")
        #endif
        #if HERMES_PUSH
        PushCenter.shared.attach(self)
        #endif
        HangDiagnostics.shared.start()
        finishLaunchAfterFirstFrame()
        #if os(macOS)
        watchSleep()
        watchActivation()
        #else
        watchProtectedData()
        #endif
    }

    private func makeWorkspace(_ bot: BotConfiguration, apiKey: String?) -> BotWorkspace {
        let workspace = BotWorkspace(bot: bot, apiKey: apiKey, backendCredential: backendCredential(for: bot), store: store)
        workspace.app = self
        return workspace
    }

    /// A saved gateway's workspace, with every secret it needs read after one check of its
    /// addresses (`BotStore.loadCredentials`).
    private func makeWorkspace(_ id: UUID) -> BotWorkspace? {
        guard var bot = bots.first(where: { $0.id == id }) else { return nil }
        // Started first, so the device's copy of its chats is read while the Keychain answers.
        let savedChats = SavedChats(gateway: id)
        var credentials = BotStore.GatewayCredentials()
        do {
            credentials = try loadCredentials(of: bot)
        } catch BotStore.Refusal.putBack(let pinned) {
            putBack(pinned)
            bot = bots.first { $0.id == id } ?? bot
            credentials = (try? loadCredentials(of: bot)) ?? BotStore.GatewayCredentials()
        } catch {
            // Its addresses can't be checked yet: nothing is read until they can (`retryUnreadBots`).
        }
        GatewayAccessRegistry.shared.set(credentials.access, for: bot.id, at: bot.accessAddresses)
        let workspace = BotWorkspace(bot: bot, apiKey: credentials.apiKey,
                                     backendCredential: credentials.backendCredential, store: store, saved: savedChats)
        workspace.app = self
        LaunchTrace.mark("gateway \(bot.name) built", id: "gateway \(id)")
        return workspace
    }

    private func loadCredentials(of bot: BotConfiguration) throws -> BotStore.GatewayCredentials {
        let credentials = try store.loadCredentials(for: bot)
        for status in credentials.refusals {
            ConnectionLog.logger.notice("keychain: a saved secret couldn't be read (OSStatus \(status, privacy: .public))")
        }
        return credentials
    }

    /// What can wait for the first frame: the other gateways' workspaces, then the tips.
    private func finishLaunchAfterFirstFrame() {
        Task { [weak self] in
            await FirstFrame.wait()
            self?.workspaces.buildWaiting()
            try? await Task.sleep(for: .milliseconds(300))
            HermesTips.configure()
        }
    }

    var currentWorkspace: BotWorkspace? {
        selectedBotID.flatMap { workspaces[$0] }
    }

    #if os(iOS)
    /// The Home Screen's "Message <Bot>" quick actions (`docs/bots-groups-skills.md` §1.1): the
    /// last-used gateway's Bots first, in roster order, then the other gateways'. A gateway's
    /// device copy counts, so the menu keeps its Bots while the gateway is offline.
    var botShortcutSources: [BotMessageShortcut.Source] {
        let order = bots.filter { $0.id == selectedBotID } + bots.filter { $0.id != selectedBotID }
        // Only the gateways built so far: the scene reads this before the first frame, and a
        // lookup by id would build the waiting ones there. It reads again once they're built.
        let built = workspaces.built
        return order.compactMap { bot -> BotMessageShortcut.Source? in
            guard let roster = built.first(where: { $0.id == bot.id })?.roster, roster.hasLoaded else { return nil }
            return .init(gatewayID: bot.id, gatewayName: bot.name,
                         bots: BotWidgetSelection.shownBots(roster.visibleBots))
        }
    }

    var botMessageShortcuts: [BotMessageShortcut] {
        BotMessageShortcut.items(from: botShortcutSources)
    }
    #endif

    /// An app-wide switch (a notification, a link, a new gateway): the window that was active
    /// last shows the gateway.
    func select(_ botID: UUID) {
        select(botID, in: nil)
    }

    /// The person switched a window to a gateway; the other windows keep theirs. Without a
    /// window, the one that was active last switches.
    func select(_ botID: UUID, in window: UUID?) {
        guard let workspace = workspaces[botID] else { return }
        updateWindows { $0.show(botID, in: window ?? $0.mostRecentWindow) }
        if !workspace.connection.isOnline {
            Task { await workspace.connect() }
        }
    }

    // MARK: - Windows

    /// The gateway a window shows: its own, or the last-used one until it has one.
    func gatewayID(in window: UUID) -> UUID? {
        windows.gateway(in: window)
    }

    func workspace(in window: UUID) -> BotWorkspace? {
        gatewayID(in: window).flatMap { workspaces[$0] }
    }

    /// The gateway a window comes back on: the one it showed, or the last-used one when that's gone.
    func restoredGateway(_ stored: String?) -> UUID? {
        WindowGateways.restored(stored.flatMap(UUID.init(uuidString:)), among: bots.map(\.id), lastUsed: selectedBotID)
    }

    func windowOpened(_ window: UUID, showing gateway: UUID?) {
        updateWindows { $0.open(window, showing: gateway) }
    }

    /// A Mac window's saved gateway arrived after it opened: it goes back to it, if that still exists.
    func windowRestored(_ window: UUID, showing stored: String) {
        guard let gateway = UUID(uuidString: stored), bots.contains(where: { $0.id == gateway }) else { return }
        updateWindows { $0.restore(gateway, in: window) }
    }

    func windowClosed(_ window: UUID) {
        updateWindows { $0.close(window) }
    }

    func windowBecameActive(_ window: UUID) {
        updateWindows { $0.activate(window) }
    }

    func window(_ window: UUID, isVisible: Bool) {
        updateWindows { $0.setVisible(isVisible, window: window) }
    }

    /// Gateways kept connected now: every one a visible window shows.
    @ObservationIgnored private var keptConnected: Set<UUID> = []

    private func updateWindows(_ change: (inout WindowGateways) -> Void) {
        var updated = windows
        change(&updated)
        guard updated != windows else { return }
        if updated.lastUsed != windows.lastUsed {
            UserDefaults.standard.set(updated.lastUsed?.uuidString, forKey: PreferenceKey.selectedBot)
        }
        windows = updated
        keepShownGatewaysConnected()
    }

    /// Every gateway a visible window shows keeps checking its connection; the others stop. While
    /// the app is away nothing starts: coming back starts them (`didBecomeActive`).
    private func keepShownGatewaysConnected() {
        let kept = windows.keptConnected
        // Only built ones: a gateway still waiting to be built isn't connected yet.
        for workspace in workspaces.built where !kept.contains(workspace.id) {
            workspace.stopKeepingConnected()
        }
        guard backgroundedAt == nil else {
            keptConnected.formIntersection(kept)
            return
        }
        for id in kept.subtracting(keptConnected) {
            guard let workspace = workspaces[id] else { continue }
            workspace.keepConnected()
            if !workspace.connection.isOnline {
                Task { await workspace.connect() }
            }
        }
        if kept != keptConnected {
            ConnectionLog.logger.notice("app: \(kept.count, privacy: .public) gateways shown in \(self.windows.windowCount, privacy: .public) windows keep connected")
        }
        keptConnected = kept
    }

    /// The gateways visible windows show.
    private var shownWorkspaces: [BotWorkspace] {
        windows.keptConnected.compactMap { workspaces[$0] }
    }

    // MARK: - Secrets

    /// A Bot's key, read only for the addresses it was saved for (`BotStore.check`).
    func apiKey(for bot: BotConfiguration) -> String? {
        readSecret(of: bot) { try store.apiKey(for: $0) }
    }

    /// The access gateway's service token secret for a gateway, read only for the addresses it
    /// was saved for.
    func accessSecret(for bot: BotConfiguration) -> String? {
        readSecret(of: bot) { try store.accessSecret(for: $0) }
    }

    /// The client certificate's identity a proxy in front of `bot` gets, read only for the
    /// addresses it was saved for. Nil when the Keychain no longer has it.
    func clientIdentity(for bot: BotConfiguration) -> ClientIdentity? {
        readSecret(of: bot) { try store.clientIdentity(for: $0) }
    }

    /// The access gateway's session from its sign-in page (`docs/connecting-and-voice.md` §11.10),
    /// read only for the addresses it was saved for. Kept after it runs out, so Access can say who
    /// it was and when it ended.
    func accessSession(for bot: BotConfiguration) -> AccessSession? {
        readSecret(of: bot) { try store.accessSession(for: $0) }
    }

    /// The extra headers' values for `bot`'s gateway (`docs/connecting-and-voice.md` §11.11), by
    /// name, read only for the addresses they were saved for. Empty when none can be read.
    func accessHeaders(for bot: BotConfiguration) -> [String: String] {
        guard bot.access?.usesExtraHeaders == true else { return [:] }
        return readSecret(of: bot) { try store.accessHeaders(for: $0) } ?? [:]
    }

    /// Saves what the sign-in page gave for a saved gateway (the chat's and Setup's Sign In…),
    /// then reconnects: the connection, Bot Mode and every reply that lost its stream when the
    /// access gateway turned the app away pick up where they stopped.
    func saveAccessSession(_ session: AccessSession, for botID: UUID) throws {
        guard let index = bots.firstIndex(where: { $0.id == botID }) else { return }
        var bot = bots[index]
        var access = bot.access ?? .none
        access.method = .browserSignIn
        access.clientID = ""
        bot.access = access
        // A new session changes access, so the workspace reconnects and resumes (`BotWorkspace.update`).
        try updateBot(bot, apiKey: nil, accessSession: .set(session))
    }

    /// A Bot's Bot Mode sign-in, read only for the addresses it was saved for.
    func backendCredential(for bot: BotConfiguration) -> BackendCredential? {
        readSecret(of: bot) { try store.backendCredential(for: $0) }
    }

    /// Where client certificates are kept: the Keychain, but in memory for a Debug run with
    /// `-HERMES_MEMORY_CERTIFICATES` (docs/development.md), so a check on the Mac never adds one
    /// to its keychain.
    private static var certificateStore: ClientIdentityStore {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_MEMORY_CERTIFICATES") { return .inMemory() }
        #endif
        return .keychain
    }

    /// The certificate identities no saved gateway names any more go from the Keychain.
    private func releaseCertificate(_ fingerprint: String?) {
        let inUse = bots.compactMap { $0.access?.clientCertificate?.fingerprint }
        try? store.identities.release(fingerprint, stillUsed: inUse)
    }

    /// Hands every transport what this gateway's requests carry past its access gateway
    /// (`docs/connecting-and-voice.md` §11.6), for its own addresses alone. Nothing while its
    /// addresses can't be confirmed, like the key.
    private func registerAccess(_ bot: BotConfiguration) {
        GatewayAccessRegistry.shared.set(store.accessCredentials(for: bot), for: bot.id, at: bot.accessAddresses)
    }

    /// Nothing is read for a Bot whose addresses the Keychain can't confirm yet; addresses
    /// bots.json changed under the app go back to the saved ones here too. A read the Keychain
    /// refused gives nil as well, and the store remembers it, so the secret isn't taken for one
    /// that isn't saved (`BotStore.foundNone`) and is read again (`retryUnreadBots`).
    private func readSecret<Secret>(of bot: BotConfiguration, _ read: (BotConfiguration) throws -> Secret?) -> Secret? {
        do {
            return try read(bot)
        } catch BotStore.Refusal.putBack(let saved) {
            putBack(saved)
            return nil
        } catch KeychainStore.Failure.unexpectedStatus(let status) {
            ConnectionLog.logger.notice("keychain: a saved secret couldn't be read (OSStatus \(status, privacy: .public))")
            return nil
        } catch {
            return nil
        }
    }

    /// The store found other addresses than the ones this Bot's secrets were saved for, and put
    /// the saved ones back in the file (`BotStore.check`): the app goes back to them as well.
    private func putBack(_ saved: BotConfiguration) {
        guard let index = bots.firstIndex(where: { $0.id == saved.id }) else { return }
        var bot = bots[index]
        bot.baseURL = saved.baseURL
        bot.backend = saved.backend
        bots[index] = bot
        registerAccess(bot)
        workspaces[bot.id]?.update(bot: bot, apiKey: apiKey(for: bot), keyChanged: true)
    }

    /// A Bot loaded while the Keychain was locked, or whose secrets it refused to read since, has
    /// no key or sign-in yet (`BotStore.needsAnotherRead`): it connects again, and reads them once
    /// its addresses check out and the Keychain answers.
    private func retryUnreadBots() {
        // Built ones only: a waiting gateway reads its secrets when it's built.
        for workspace in workspaces.built where store.needsAnotherRead(workspace.bot) {
            registerAccess(workspace.bot)
            if windows.keptConnected.contains(workspace.id) {
                Task { await workspace.connect() }
            } else {
                workspace.roster?.connectIfNeeded()
            }
        }
    }

    #if os(iOS)
    /// The Keychain opens with the device's first unlock.
    private func watchProtectedData() {
        NotificationCenter.default.addObserver(forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.retryUnreadBots() }
        }
    }
    #endif

    // MARK: - Editing bots

    /// The first gateway was just paired: setup runs for it (model, about you, starting points;
    /// `docs/onboarding.md` §3).
    var setupGatewayID: UUID?
    /// What's New is up: the plugin ask waits for it (`docs/plugins.md` §3.3).
    var isShowingWhatsNew = false
    /// The build the Mac's Version History window selects when it next opens or comes forward
    /// (`docs/onboarding.md` §5.3).
    var versionHistoryFocus: String?

    @discardableResult
    func addBot(
        name: String, baseURL: URL, apiKey: String, accent: BotAccent,
        backend: BackendLink? = nil, backendCredential: BackendCredential? = nil,
        access: GatewayAccess? = nil, accessSecret: String? = nil, certificate identity: ClientIdentity? = nil,
        accessSession: AccessSession? = nil, accessHeaders: [String: String] = [:], startsSetup: Bool = true
    ) throws -> BotConfiguration {
        let isFirst = bots.isEmpty
        let access = access.flatMap { $0.isEnabled ? $0 : nil }
        let bot = BotConfiguration(name: name, baseURL: baseURL, accent: accent.rawValue, backend: backend, access: access)
        try store.setAPIKey(apiKey, for: bot.id)
        if access?.method == .serviceToken {
            try store.setAccessSecret(accessSecret, for: bot.id)
        }
        if access?.method == .browserSignIn, let accessSession {
            try store.setAccessSession(accessSession, for: bot.id)
        }
        if let access, access.usesExtraHeaders {
            try store.setAccessHeaders(Self.headers(accessHeaders, namedIn: access), for: bot.id)
        }
        if access?.clientCertificate != nil, let identity {
            try store.identities.save(identity)
        }
        if let backendCredential {
            try store.setBackendCredential(backendCredential, for: bot.id)
        }
        var updated = bots
        updated.append(bot)
        do {
            try store.save(updated, edited: bot)
        } catch {
            try? store.save(bots)
            try? store.removeAPIKey(for: bot.id)
            releaseCertificate(access?.clientCertificate?.fingerprint)
            throw error
        }
        bots = updated
        registerAccess(bot)
        workspaces[bot.id] = makeWorkspace(bot, apiKey: apiKey)
        select(bot.id)
        if startsSetup {
            PairingArrivalStore.shared.noteFirstPairing(gateway: bot)
        }
        if isFirst, startsSetup { setupGatewayID = bot.id }
        return bot
    }

    /// What an edit does to the access gateway's sign-in session.
    enum SessionChange: Equatable {
        /// Keeps the saved one, while browser sign-in stays chosen and the address the same.
        case keep
        /// Saves this one, or signs out with nil.
        case set(AccessSession?)
    }

    /// Saves edits. Pass `apiKey` only when the key changed, `backendCredential` only after a
    /// fresh Bot Mode sign-in, `accessSecret` only when the service token's secret changed,
    /// `certificate`, the identity of the access's client certificate, when one was imported,
    /// `accessSession` when the sign-in changed, `accessHeaders`, every extra header's value, when
    /// the editor showed them, `original`, the Bot as an editor showed it,
    /// when there is one, and `botModeStop` when Edit Gateway already knows Bot Mode can't work
    /// there, so it starts stopped instead of trying (`docs/setup.md` §4.1).
    func updateBot(
        _ bot: BotConfiguration, apiKey: String?, backendCredential: BackendCredential? = nil,
        accessSecret: String? = nil, certificate identity: ClientIdentity? = nil,
        accessSession: SessionChange = .keep, accessHeaders: [String: String]? = nil,
        editing original: BotConfiguration? = nil, botModeStop: BotModeStop? = nil
    ) throws {
        guard let index = bots.firstIndex(where: { $0.id == bot.id }) else { return }
        // The edit moves where the Bot's secrets may go, so it starts from addresses they were
        // saved for: ones bots.json changed under the app go back to the saved ones, here and in
        // the edit wherever the person left them as they were.
        var bot = bot
        let basis = original ?? bots[index]
        do {
            try store.check(basis)
        } catch BotStore.Refusal.putBack(let saved) {
            putBack(saved)
            if bot.baseURL == basis.baseURL { bot.baseURL = saved.baseURL }
            if bot.backend == basis.backend { bot.backend = saved.backend }
        }
        var updated = bots
        updated[index] = bot
        let backendMoved = bot.backend == nil || bot.backend?.url != bots[index].backend?.url
        // A session goes with browser sign-in, and belongs to the address it was signed in for:
        // a new address keeps none unless the edit signed in there.
        let session: AccessSession?? = if bot.access?.method != .browserSignIn {
            .some(nil)
        } else if case .set(let session) = accessSession {
            .some(session)
        } else {
            bot.baseURL != bots[index].baseURL ? .some(nil) : nil
        }
        let sessionChanged = session.map { $0 != self.accessSession(for: bots[index]) } ?? false
        // Extra headers' values are kept for the names the edit kept, or replaced by the editor's.
        let headers = Self.headers(accessHeaders ?? self.accessHeaders(for: bots[index]), namedIn: bot.access)
        let headersChanged = headers != self.accessHeaders(for: bots[index])
        let accessChanged = bot.access != bots[index].access || accessSecret != nil || sessionChanged || headersChanged
        try store.save(updated, edited: bot, previous: bots) {
            if let apiKey {
                try store.setAPIKey(apiKey, for: bot.id)
            }
            if let backendCredential {
                try store.setBackendCredential(backendCredential, for: bot.id)
            } else if backendMoved {
                try? store.setBackendCredential(nil, for: bot.id)
            }
            if bot.access?.method != .serviceToken {
                try store.setAccessSecret(nil, for: bot.id)
            } else if let accessSecret {
                try store.setAccessSecret(accessSecret, for: bot.id)
            }
            if let session, sessionChanged {
                try store.setAccessSession(session, for: bot.id)
            }
            if headersChanged || bot.access?.usesExtraHeaders != true {
                try store.setAccessHeaders(headers, for: bot.id)
            }
            if bot.access?.clientCertificate != nil, let identity {
                try store.identities.save(identity)
            }
        }
        let previousCertificate = bots[index].access?.clientCertificate?.fingerprint
        bots = updated
        if previousCertificate != bot.access?.clientCertificate?.fingerprint { releaseCertificate(previousCertificate) }
        registerAccess(bot)
        // A Save that found Bot Mode able to work lifts an earlier stop, even with the sign-in
        // unchanged: the backend may have been fixed since (`docs/setup.md` §4.1).
        let liftsStop = bot.backend != nil && botModeStop == nil && workspaces[bot.id]?.roster?.stop != nil
        workspaces[bot.id]?.update(
            bot: bot, apiKey: apiKey ?? self.apiKey(for: bot), keyChanged: apiKey != nil,
            backendSignInChanged: backendCredential != nil || liftsStop, accessChanged: accessChanged,
            botModeStop: botModeStop
        )
    }

    /// The values of the extra headers `access` names, and no others.
    private static func headers(_ values: [String: String], namedIn access: GatewayAccess?) -> [String: String] {
        let names = Set(access?.extraHeaderNames ?? [])
        return values.filter { names.contains($0.key) }
    }

    func removeBot(_ botID: UUID) throws {
        var updated = bots
        let certificate = bots.first { $0.id == botID }?.access?.clientCertificate?.fingerprint
        updated.removeAll { $0.id == botID }
        try store.save(updated)
        try? store.removeAPIKey(for: botID)
        try? store.setBackendCredential(nil, for: botID)
        GatewayAccessRegistry.shared.forget(botID)
        // Its pages close before anything else touches the gateway's stores.
        workspaces[botID]?.closeWebViews()
        #if HERMES_PUSH
        if let workspace = workspaces[botID] { PushCenter.shared.forget(workspace) }
        #endif
        workspaces[botID]?.forgetLocalData()
        workspaces[botID]?.plugins.forget()
        workspaces[botID]?.pluginHub.forget()
        workspaces[botID]?.tearDown()
        workspaces[botID]?.imageStore.removeAll()
        TranscriptCache.removeAll(gateway: botID)
        KeptTurns().removeAll(gateway: botID)
        RosterCache.remove(botID)
        BotRoster.forgetFreshStarts(botID)
        SessionsCache.remove(botID)
        LastLinesCache.remove(botID)
        ModelOptionsCache.remove(botID)
        // Its Inspector tabs.
        let inspectorKeys = ["inspector.pins.\(botID.uuidString)", "inspector.tabs.\(botID.uuidString)."]
        for key in UserDefaults.standard.dictionaryRepresentation().keys where inspectorKeys.contains(where: key.hasPrefix) {
            UserDefaults.standard.removeObject(forKey: key)
        }
        // Its Preview pages' cookies and storage, and the in-app browser's sign-ins on it
        // (`docs/web.md` §6.5), go at the next launch: deleting a store under a web view that
        // still uses it crashes WebKit, and a page on screen lets its web view go only later.
        retiredWebStores.retire([botID] + [BrowserController.retireStore(gateway: botID)].compactMap { $0 })
        workspaces[botID] = nil
        bots = updated
        releaseCertificate(certificate)
        UserDefaults.standard.removeObject(forKey: "model.\(botID.uuidString)")
        UserDefaults.standard.removeObject(forKey: "effort.\(botID.uuidString)")
        PairingArrivalStore.shared.forget(gatewayID: botID)
        // Windows on it go to the first gateway left.
        keptConnected.remove(botID)
        updateWindows { $0.remove(gateway: botID, fallback: bots.first?.id) }
    }

    /// Deletes the stores removed gateways left behind (`docs/connecting-and-voice.md` §7), at
    /// launch. No web view can use them: the sweep skips every store a current gateway uses, and
    /// nothing makes one for a gateway that's gone. One at a time, on the main actor, as WebKit
    /// expects. With nothing waiting, WebKit isn't touched at all.
    private func sweepRetiredWebStores() {
        #if DEBUG
        // `-HERMES_WEB_STORES_LOG YES`: the stores WebKit has, before and after the sweep, even
        // with nothing waiting, to show the stores are gone.
        let logs = UserDefaults.standard.bool(forKey: "HERMES_WEB_STORES_LOG")
        #else
        let logs = false
        #endif
        guard logs || !retiredWebStores.pending.isEmpty else { return }
        var inUse = Set(bots.map(\.id))
        inUse.formUnion(bots.compactMap { BrowserController.madeStoreID(gateway: $0.id) })
        webStoreSweep = Task { [retiredWebStores] in
            // WebKit's class methods for stores answer on its main run loop, which only exists once
            // WebKit has started in this process: before that, they crash on a background thread
            // and take the app down. Asking for the default store starts it.
            _ = WKWebsiteDataStore.default()
            let existing = await WKWebsiteDataStore.allDataStoreIdentifiers
            let removed = await retiredWebStores.sweep(inUse: inUse, existing: Set(existing)) {
                try await WKWebsiteDataStore.remove(forIdentifier: $0)
            }
            #if DEBUG
            if logs {
                let left = await WKWebsiteDataStore.allDataStoreIdentifiers
                print("WEBSTORES before=\(existing.map(\.uuidString).sorted()) removed=\(removed.map(\.uuidString)) after=\(left.map(\.uuidString).sorted()) waiting=\(retiredWebStores.pending.map(\.uuidString))")
            }
            #endif
        }
    }

    // MARK: - Pairing

    /// What another device needs to connect to this gateway, for its pairing QR code.
    func pairingLink(for botID: UUID) -> PairingLink? {
        guard let bot = bots.first(where: { $0.id == botID }), let key = apiKey(for: bot) else { return nil }
        var token: String?
        if bot.backend?.signIn == .token, case .sessionToken(let value)? = backendCredential(for: bot) {
            token = value
        }
        return PairingLink(name: bot.name, gateway: bot.baseURL, apiKey: key, backend: bot.backend, backendToken: token)
    }

    /// The gateway already saved for this link's address, if any.
    func existingBot(for link: PairingLink) -> BotConfiguration? {
        bots.first { $0.baseURL == link.gateway }
    }

    /// The step a pairing connect is on, for progress and for explaining a failure.
    enum PairingStep: Sendable {
        case gateway, botMode
    }

    /// A pairing connect that failed at `step`.
    struct PairingFailure: Error {
        let step: PairingStep
        let underlying: any Error
    }

    /// What a successful pairing check found, ready to save.
    struct VerifiedPairing: Sendable {
        let link: PairingLink
        let backend: BackendLink?
        let credential: BackendCredential?
        /// The Access settings the check passed with, when pairing set them
        /// (`docs/connecting-and-voice.md` §11.5); nil leaves a saved gateway's as they are.
        var access: GatewayAccessDraft?
        /// The extra headers' values the check passed with, by name.
        var accessHeaders: [String: String] = [:]
    }

    /// Checks a paired gateway and signs in to its Bot Mode (unless skipped), without saving
    /// anything yet. Each check has a deadline, so an unreachable Mac fails in seconds. `access`,
    /// the Access settings pairing shows, stands in for any saved ones while it checks.
    func verifyPairing(
        _ link: PairingLink, password: String = "", includingBotMode: Bool = true,
        access: GatewayAccessDraft? = nil, progress: (PairingStep) -> Void = { _ in }
    ) async throws -> VerifiedPairing {
        guard let access else {
            return try await checkPairing(link, password: password, includingBotMode: includingBotMode, progress: progress)
        }
        let existing = existingBot(for: link)
        let savedSecret = existing.flatMap(accessSecret(for:))
        let savedHeaders = existing.map(accessHeaders(for:)) ?? [:]
        let addresses = [link.gateway] + (includingBotMode ? [link.backend?.url].compactMap(\.self) : [])
        let credentials = access.credentials(savedSecret: savedSecret, savedExtraHeaders: savedHeaders)
        var pairing = try await GatewayAccessRegistry.shared.trying(credentials, at: addresses) {
            try await checkPairing(link, password: password, includingBotMode: includingBotMode, progress: progress)
        }
        pairing.access = access
        pairing.accessHeaders = access.headerValues(saved: savedHeaders)
        return pairing
    }

    private func checkPairing(
        _ link: PairingLink, password: String, includingBotMode: Bool, progress: (PairingStep) -> Void
    ) async throws -> VerifiedPairing {
        progress(.gateway)
        do {
            do {
                _ = try await Self.withDeadline(seconds: 12) { try await Self.probe(baseURL: link.gateway, apiKey: link.apiKey) }
            } catch where Self.failedFast(error) {
                // iOS asks for Local Network access on the first try and fails it; try once more.
                try await Task.sleep(for: .seconds(1.5))
                _ = try await Self.withDeadline(seconds: 12) { try await Self.probe(baseURL: link.gateway, apiKey: link.apiKey) }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw PairingFailure(step: .gateway, underlying: error)
        }
        let backend = includingBotMode ? link.backend : nil
        var credential: BackendCredential?
        if let backend {
            progress(.botMode)
            do {
                credential = try await Self.withDeadline(seconds: 20) {
                    try await Self.probeBackend(
                        url: backend.url, signIn: backend.signIn, token: link.backendToken ?? "",
                        username: backend.username ?? "", password: password, existing: nil
                    ).credential
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw PairingFailure(step: .botMode, underlying: error)
            }
        }
        try Task.checkCancellation()
        return VerifiedPairing(link: link, backend: backend, credential: credential)
    }

    /// Saves a verified pairing: a new gateway, or the one already saved for this address
    /// (keeping its Bot Mode when the code has none). Makes it the current gateway.
    @discardableResult
    func save(_ pairing: VerifiedPairing) throws -> BotConfiguration {
        let link = pairing.link
        if var bot = existingBot(for: link) {
            if let backend = pairing.backend { bot.backend = backend }
            if let access = pairing.access { bot.access = access.access }
            try updateBot(
                bot, apiKey: link.apiKey, backendCredential: pairing.credential, accessSecret: pairing.access?.typedSecret,
                certificate: pairing.access?.identity, accessSession: pairing.access.map { .set($0.savedSession) } ?? .keep,
                accessHeaders: pairing.access == nil ? nil : pairing.accessHeaders
            )
            select(bot.id)
            return bot
        }
        return try addBot(
            name: link.name, baseURL: link.gateway, apiKey: link.apiKey, accent: .gold,
            backend: pairing.backend, backendCredential: pairing.credential,
            access: pairing.access?.access, accessSecret: pairing.access?.typedSecret, certificate: pairing.access?.identity,
            accessSession: pairing.access?.savedSession, accessHeaders: pairing.accessHeaders
        )
    }

    /// A connection refused or blocked outright (not a timeout): worth one quick retry.
    nonisolated static func failedFast(_ error: any Error) -> Bool {
        if let error = error as? URLError { return error.code != .timedOut && error.code != .cancelled }
        if case .unreachable(_, let reason)? = error as? HermesError { return reason != .timedOut }
        return false
    }

    /// Runs `operation`, giving up with a timeout after `seconds`.
    nonisolated static func withDeadline<T: Sendable>(
        seconds: Double, _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    // MARK: - Lifecycle

    /// Every window's scene reports becoming active (`RootView`): with several windows open, the
    /// ones after the first, in the same moment, have nothing left to start. A gateway a window
    /// newly shows starts on its own (`keepShownGatewaysConnected`).
    func didBecomeActive() {
        let now = ContinuousClock.now
        if backgroundedAt == nil, let last = lastActivated, now - last < .milliseconds(250) { return }
        lastActivated = now
        let returning = backgroundedAt.map { Date.now.timeIntervalSince($0) > 5 } ?? false
        backgroundedAt = nil
        let shown = shownWorkspaces
        keptConnected = Set(shown.map(\.id))
        #if os(iOS)
        // A key read at a locked wake in the background can be refused; in front it can be read.
        retryUnreadBots()
        #endif
        ShareInbox.shared.syncCatalog(from: self)
        ShareInbox.shared.drainPending(in: self)
        frontMoved()
        switch activations.activate(returning: returning) {
        case .resume:
            resumeConnections(shown: shown)
        case .join:
            // A return is still flushing the connections: it fetches and catches up for this
            // window too when it ends.
            ConnectionLog.logger.notice("app: active again while connections renew; that return catches up")
        case .recycle(let ticket):
            // After an absence the pooled connections may be dead: new ones first, so the reads
            // that start next don't each find a dead one and try again.
            ConnectionLog.logger.notice("app: back after an absence; renewing connections first")
            Task {
                await recycleConnections()
                guard activations.flushed(ticket) else {
                    ConnectionLog.logger.notice("app: a newer return or leaving replaced this return")
                    return
                }
                // Read again: a window may have opened or closed while the flush ran.
                let shown = shownWorkspaces
                ConnectionLog.logger.notice("app: connections renewed; \(shown.count, privacy: .public) gateways shown catch up")
                resumeConnections(shown: shown)
                // The chats on screen show what happened while the app was away without waiting
                // for the socket to come back.
                for workspace in shown { workspace.currentConversation.catchUpOnReturn() }
            }
        }
    }

    private func resumeConnections(shown: [BotWorkspace]) {
        let kept = Set(shown.map(\.id))
        for workspace in workspaces.built where !kept.contains(workspace.id) {
            workspace.roster?.resume()
        }
        for workspace in shown { workspace.didBecomeActive() }
    }

    /// Every window is gone or hidden: Bot rosters stop polling until the app is back.
    func didEnterBackground() {
        backgroundedAt = .now
        activations.leave()
        #if os(iOS)
        // iOS suspends the app: Hermes is told its browser went away rather than waiting it out
        // (`docs/web.md` §6.5). The next turn registers it again.
        BrowserController.detachAll()
        #endif
        keptConnected = []
        for workspace in workspaces.built {
            workspace.stopKeepingConnected()
            workspace.roster?.didEnterBackground()
        }
        // Before the push layer tells the plugin what the badge counts as the app leaves.
        frontMoved()
        #if os(iOS)
        scheduleRefresh()
        #endif
    }

    #if os(iOS)
    /// iOS lets the app run now and then while it's away (`.backgroundTask(.appRefresh)`): the
    /// chats it keeps current are read then too, for when no `sync` push comes
    /// (`docs/notifications.md` §2).
    static let refreshTask = "co.caffeinatedcode.hermes.refresh"

    private func scheduleRefresh() {
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }

    func refreshInBackground() async {
        scheduleRefresh()
        guard let workspace = currentWorkspace else { return }
        let chats = workspace.chatsToKeepCurrent(showing: true)
        let began = Date.now
        ConnectionLog.logger.notice("refresh: keeping \(chats.count, privacy: .public) chats current")
        await workspace.keepCurrent(chats: chats, within: .seconds(20))
        ConnectionLog.logger.notice("refresh: chats read in \(Int(Date.now.timeIntervalSince(began) * 1000), privacy: .public)ms")
    }
    #endif

    /// New connections for the next requests after an absence: the pooled ones may have died
    /// while the app was suspended (or the Mac asleep). A read that starts first and finds a dead
    /// one tries once more on its own (`HermesClient.load`).
    private func recycleConnections() async {
        let rosters = workspaces.built.compactMap(\.roster)
        #if DEBUG
        // `-HERMES_RECYCLE_HOLD <seconds>` keeps a return renewing for that long, so a check can
        // activate the app again (Control Center, a second window) while it does.
        if let hold = UserDefaults.standard.string(forKey: "HERMES_RECYCLE_HOLD").flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(hold))
        }
        #endif
        await HermesClient.recycleConnections()
        for roster in rosters {
            await roster.recycleConnections()
        }
    }

    #if os(macOS)
    /// A sleeping Mac's connections die without a word: the sockets close before it sleeps and
    /// come back as it wakes, so the first minute after waking isn't spent on a dead one.
    private func watchSleep() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.didWake() }
        }
    }

    private func willSleep() {
        ConnectionLog.logger.notice("app: the Mac is going to sleep")
        activations.leave()
        keptConnected = []
        for workspace in workspaces.built {
            workspace.stopKeepingConnected()
            workspace.roster?.willSleep()
        }
    }

    private func didWake() {
        ConnectionLog.logger.notice("app: the Mac woke")
        keptConnected = Set(shownWorkspaces.map(\.id))
        // The sockets died with the sleep: new ones before the reads the wake starts. A window
        // becoming active meanwhile joins this wake rather than cancelling it.
        guard case .recycle(let ticket) = activations.activate(returning: true) else { return }
        Task {
            await recycleConnections()
            guard activations.flushed(ticket) else { return }
            let shown = shownWorkspaces
            let kept = Set(shown.map(\.id))
            for workspace in workspaces.built where !kept.contains(workspace.id) {
                workspace.roster?.didWake()
            }
            for workspace in shown { workspace.didWake() }
            for workspace in shown { workspace.currentConversation.catchUpOnReturn() } // what came while it slept
        }
    }

    /// Behind other apps the gateways on screen are checked every 2 minutes, not every 30 s
    /// (`BotWorkspace.nextCheck`); back in front, a check that's due goes now.
    private func watchActivation() {
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.retryUnreadBots()
                for workspace in self?.shownWorkspaces ?? [] { workspace.cameToFront() }
                self?.frontMoved()
                // A share the Mac Share menu left while Hermes stayed open (`docs/composer.md` §8.6).
                if let self { ShareInbox.shared.drainPending(in: self) }
            }
        }
        // The person shares from Finder or another app, so the Mac Share menu's destinations are
        // brought up to date as Hermes goes behind them (`docs/composer.md` §8.6).
        center.addObserver(forName: NSApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { ShareInbox.shared.syncCatalog(from: self) }
            }
        }
        // Behind other apps or a locked screen nobody reads the open chat (`BotRoster.isInFront`).
        for name in [NSApplication.didResignActiveNotification, ScreenLock.didChange] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.frontMoved() }
            }
        }
    }
    #endif

    /// The app moved in or out of front: the open chat is read again, or counts like any other
    /// until the person is back (`docs/inbox.md` §4), and the badge follows at once.
    private func frontMoved() {
        for workspace in workspaces.built { workspace.unread.frontMoved() }
    }

    // MARK: - Probing

    struct ProbeResult: Sendable {
        var version: String?
        var agentName: String?
    }

    /// Checks an address and key before saving them, in the order a person would debug:
    /// is anything there, is it Hermes, does the key work, is it new enough.
    /// It goes on a connection of its own, so a proxy in front asks for the certificate being
    /// tried even while the live connection to the same gateway is up.
    nonisolated static func probe(baseURL: URL, apiKey: String) async throws -> ProbeResult {
        let session = HermesClient.checkingSession()
        defer { session.finishTasksAndInvalidate() }
        let client = HermesClient(baseURL: baseURL, apiKey: apiKey, session: session)
        let health = try await client.health()
        let capabilities = try await client.capabilities()
        guard capabilities.supportsNativeClient else { throw HermesError.unsupportedServer }
        return ProbeResult(version: health.version, agentName: capabilities.model)
    }

    struct BackendProbe: Sendable {
        var credential: BackendCredential?
        var version: String?
        var botCount: Int
    }

    /// Signs in to a Bot Mode backend and reads its roster once, before the link is saved.
    nonisolated static func probeBackend(
        url: URL, signIn: BackendLink.SignIn, token: String, username: String, password: String,
        existing: BackendCredential?
    ) async throws -> BackendProbe {
        let client = BackendClient(baseURL: url, credential: existing)
        let status = try await client.status()
        switch signIn {
        case .automatic:
            if status.authRequired {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "This backend needs a sign-in. Choose “Username & password”."))
            }
            // A gateway's Webapp keeps its token to itself: `tokenNotFound` goes up as it is, and
            // reads as `bot.tokenWithheld` with the token steps (`docs/setup.md` §4.1).
            _ = try await client.discoverSessionToken()
        case .token:
            if !token.isEmpty {
                await client.useSessionToken(token)
            } else if existing == nil {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "Paste the backend's session token."))
            }
        case .password:
            if !password.isEmpty {
                try await client.signIn(username: username, password: password)
            } else if existing == nil {
                throw HermesError.server(status: 401, code: nil, message: String(localized: "Enter the backend's username and password."))
            }
        }
        let socket = GatewaySocket(url: try await client.gatewaySocketURL())
        try await socket.connect()
        defer { Task { await socket.close() } }
        let result = try await socket.request("profiles.list", ["include_sessions": .bool(false)], timeout: .seconds(30))
        var count = 0
        if case .array(let rows)? = result["profiles"] { count = rows.count }
        return BackendProbe(credential: await client.credential, version: status.version, botCount: count)
    }

    #if DEBUG
    /// A session to open on launch (`-HERMES_OPEN_SESSION <id>`), for screenshot automation.
    func takeLaunchSession() -> String? {
        guard !launchSessionTaken else { return nil }
        launchSessionTaken = true
        return ProcessInfo.processInfo.environment["HERMES_OPEN_SESSION"] ?? UserDefaults.standard.string(forKey: "HERMES_OPEN_SESSION")
    }

    @ObservationIgnored private var launchSessionTaken = false

    /// Lets UI tests and screenshot runs start against a mock gateway without typing.
    private func bootstrapFromEnvironment() {
        // Environment variables, or `-HERMES_BOOTSTRAP_URL value` launch arguments.
        let environment = ProcessInfo.processInfo.environment
        let defaults = UserDefaults.standard
        func value(_ name: String) -> String? { environment[name] ?? defaults.string(forKey: name) }
        // `none` unlinks Bot Mode from the first gateway (UI tests of what needs it).
        if let first = bots.first, first.backend != nil, value("HERMES_BOOTSTRAP_BACKEND") == "none" {
            var bot = first
            bot.backend = nil
            try? updateBot(bot, apiKey: nil)
        }
        // A signed-in Bot Mode (`HERMES_BOOTSTRAP_BACKEND_PASSWORD`, user admin): the mock started
        // with `--password`, which is what Hermes lets drive the app's browser (`docs/web.md` §6).
        let password = value("HERMES_BOOTSTRAP_BACKEND_PASSWORD")
        // Or a pasted session token (`HERMES_BOOTSTRAP_BACKEND_TOKEN`), as a gateway's Webapp needs
        // (`docs/setup.md` §4.1), for a gateway added on this launch.
        let token = value("HERMES_BOOTSTRAP_BACKEND_TOKEN")
        func link(_ url: URL) -> BackendLink {
            if password != nil { return BackendLink(url: url, signIn: .password, username: "admin") }
            return BackendLink(url: url, signIn: token == nil ? .automatic : .token)
        }
        defer {
            if let password, let first = bots.first, first.backend?.signIn == .password, backendCredential(for: first) == nil {
                Task { try? await self.workspaces[first.id]?.roster?.signIn(username: "admin", password: password) }
            }
        }
        if let first = bots.first, first.backend == nil, value("HERMES_BOOTSTRAP_BACKEND") != "none",
           let backend = value("HERMES_BOOTSTRAP_BACKEND").flatMap(BackendLink.normalizedURL(from:)) {
            var bot = first
            bot.backend = link(backend)
            try? updateBot(bot, apiKey: nil)
        }
        guard bots.isEmpty,
              let address = value("HERMES_BOOTSTRAP_URL"), let url = BotConfiguration.normalizedURL(from: address),
              let key = value("HERMES_BOOTSTRAP_KEY")
        else { return }
        let backend = value("HERMES_BOOTSTRAP_BACKEND").flatMap { $0 == "none" ? nil : BackendLink.normalizedURL(from: $0) }.map(link)
        // A service token for the mock access gateway (`docs/connecting-and-voice.md` §11.7).
        let accessID = value("HERMES_BOOTSTRAP_ACCESS_ID")
        var access = accessID.map { GatewayAccess(method: .serviceToken, clientID: $0) }
        // Or browser sign-in, signed out, so the first thing the chat offers is Sign In… (§11.10).
        if value("HERMES_BOOTSTRAP_ACCESS") == "browser" {
            access = GatewayAccess(method: .browserSignIn)
        }
        // A client certificate for the mock mTLS proxy (`Tools/mock-hermes/mtls_proxy.py`): its
        // .p12 and the fixture's password.
        let certificate = value("HERMES_BOOTSTRAP_CERTIFICATE").flatMap { path in
            FileManager.default.contents(atPath: path).flatMap { data in
                try? ClientCertificate.open(
                    data, password: value("HERMES_BOOTSTRAP_CERTIFICATE_PASSWORD") ?? "",
                    fileName: URL(filePath: path).lastPathComponent
                )
            }
        }
        if let certificate {
            access = access ?? GatewayAccess(method: .none)
            access?.clientCertificate = certificate.0
        }
        // Extra headers for the mock access gateway, as "Name=value;Name=value" (§11.11).
        var headers: [String: String] = [:]
        for pair in (value("HERMES_BOOTSTRAP_ACCESS_HEADERS") ?? "").split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            headers[parts[0]] = parts[1]
        }
        if !headers.isEmpty {
            access = access ?? GatewayAccess(method: .none)
            access?.extraHeaderNames = headers.keys.sorted()
        }
        _ = try? addBot(
            name: value("HERMES_BOOTSTRAP_NAME") ?? "Hermes", baseURL: url, apiKey: key, accent: .gold, backend: backend,
            backendCredential: backend == nil ? nil : token.map(BackendCredential.sessionToken), access: access,
            accessSecret: value("HERMES_BOOTSTRAP_ACCESS_SECRET"), certificate: certificate?.1, accessHeaders: headers,
            startsSetup: false
        )
    }
    #endif
}

/// The gateways' workspaces (`docs/architecture.md`, Keeping it fast). Only the one shown at launch is built
/// before the first frame; the others wait until the first frame is drawn (`buildWaiting`) or
/// until something asks for one, whichever comes first.
@MainActor
@Observable
final class Workspaces {
    /// Counts gateways added and removed. Building a waiting one changes nothing a reader sees,
    /// so a view that asks for one never changes state it reads.
    private var revision = 0
    @ObservationIgnored private var workspaces: [UUID: BotWorkspace] = [:]
    @ObservationIgnored private var waiting: Set<UUID> = []
    /// Until the first frame (`buildWaiting`), `values` leaves the waiting gateways waiting: a
    /// window's first activation can come before it, and building them there is the cost the
    /// first frame was spared.
    @ObservationIgnored private var holdsWaiting = true
    /// Builds a saved gateway's workspace.
    @ObservationIgnored var builder: ((UUID) -> BotWorkspace?)?

    subscript(id: UUID) -> BotWorkspace? {
        get {
            _ = revision
            return workspace(id)
        }
        set {
            waiting.remove(id)
            workspaces[id] = newValue
            revision += 1
        }
    }

    /// Every gateway's workspace, the waiting ones built first once the first frame is drawn.
    var values: [BotWorkspace] {
        _ = revision
        if !holdsWaiting { buildWaiting() }
        return Array(workspaces.values)
    }

    /// Every gateway, built or not.
    var keys: [UUID] {
        _ = revision
        return Array(workspaces.keys) + Array(waiting)
    }

    var isEmpty: Bool {
        _ = revision
        return workspaces.isEmpty && waiting.isEmpty
    }

    /// The workspaces built so far, for work that only concerns those (stopping connections).
    var built: [BotWorkspace] {
        _ = revision
        return Array(workspaces.values)
    }

    /// A saved gateway that is built when first asked for.
    func wait(for id: UUID) {
        guard workspaces[id] == nil else { return }
        waiting.insert(id)
        revision += 1
    }

    /// Called after the first frame, outside any view's body, so the readers that saw only the
    /// built gateways (`values` until now) are told once that the others exist.
    func buildWaiting() {
        holdsWaiting = false
        guard !waiting.isEmpty else { return }
        for id in waiting { _ = workspace(id) }
        revision += 1
    }

    private func workspace(_ id: UUID) -> BotWorkspace? {
        if let workspace = workspaces[id] { return workspace }
        // Out of the waiting set first, so a build that reads its own gateway back (a put-back
        // address) finds none rather than starting another.
        guard waiting.remove(id) != nil, let workspace = builder?(id) else { return nil }
        workspaces[id] = workspace
        return workspace
    }
}

/// Waits for the first frame of the app's first window, for launch work that can come after it.
@MainActor
private enum FirstFrame {
    static func wait() async {
        #if os(macOS)
        await WindowOnScreen.wait()
        #else
        // A scene turns active once its first frame is on screen.
        let active = { UIApplication.shared.connectedScenes.contains { $0.activationState == .foregroundActive } }
        let deadline = ContinuousClock.now + .seconds(3)
        while !active(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        #endif
    }
}
