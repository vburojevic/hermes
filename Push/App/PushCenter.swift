import HermesKit
import HermesPush
import Observation
import os
import SwiftUI
import UserNotifications
#if os(iOS)
import UIKit
import WidgetKit
#else
import AppKit
#endif

/// Push notifications in the app (`docs/notifications.md`): permission, the APNs token and this
/// device's key, registration with each gateway's `hermes-app-push` plugin, preferences, where the
/// person is (so the chat on screen never banners), the badge, and opening a notification.
///
/// iPhone and iPad get remote notices through the gateway plugin and the relay. The Mac posts its
/// own notifications from its live connections while the app runs (`MacNotifier`).
@MainActor
@Observable
final class PushCenter {
    static let shared = PushCenter()
    static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "push")

    /// A push call whose failure has no row of its own (`docs/errors.md` §15.5): its domain and
    /// code only, since a `URLError`'s description carries the address.
    static func logQuiet(_ what: StaticString, _ error: any Error) {
        let failure = error as NSError
        log.notice("\(String(describing: what), privacy: .public) failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
    }

    /// What push looks like for one gateway.
    enum GatewayState: Equatable {
        case unknown
        case checking
        /// The plugin answered (and, on iPhone, has this device). `relay` says whether it can reach
        /// the push relay, or that it didn't say (`docs/errors.md` §13.1 push.relay).
        case on(relay: AppPushClient.RelayHealth)
        /// The plugin answered, but this iPhone isn't on its list: no permission, or no push
        /// address from Apple yet (`docs/setup.md` §4.13). Why, in words.
        case notRegistered(String)
        /// The person stopped notifications from this gateway on this device: it stays off the
        /// gateway's list, and on the Mac its requests off the Dock, until Set Up (`docs/setup.md` §4.13).
        case stopped
        /// The gateway has no `/app-push` command: Set Up Push.
        case notInstalled
        /// No Bot Mode link, so the app can't reach the gateway's commands.
        case needsBackend
        /// Bot Mode's sign-in was refused, so it stopped trying: Edit Sign-In…, never Check Again
        /// (`docs/notifications.md` §5).
        case needsSignIn
        case offline
        /// The check failed: the plugin's refusal, an answer this app can't read, or the connection.
        case failed(Problem)

        var isOn: Bool { if case .on = self { true } else { false } }

        /// The relay's row while push is on but the relay is down or unchecked.
        func relayProblem(gateway: String) -> Problem? {
            guard case .on(let relay) = self else { return nil }
            return Problem.pushRelay(relay, gateway: gateway)
        }
    }

    /// Why the permission sheet is showing.
    enum PrimeReason: String, Identifiable {
        case approval, longTurn
        var id: String { rawValue }
    }

    private(set) var authorization: UNAuthorizationStatus = .notDetermined
    private(set) var showPreviews: UNShowPreviewsSetting = .always
    private(set) var timeSensitive: UNNotificationSetting = .notSupported
    private(set) var deviceToken: String?
    /// Why Apple gave this device no push address, and its domain and code for Copy Details.
    private(set) var tokenError: (text: String, detail: Problem.Detail)?
    /// Notices the Notification Service couldn't open here, so they showed only the relay's text
    /// (`docs/errors.md` §13.2 push.undecryptable). Read on each return to the app.
    private(set) var unreadable: PushShared.UnreadableNotices?
    private(set) var gatewayStates: [UUID: GatewayState] = [:]
    var preferences: PushPreferences {
        didSet {
            guard preferences != oldValue else { return }
            shared.preferences = preferences
            schedulePreferenceSync()
            #if os(iOS)
            if preferences.showDetails != oldValue.showDetails {
                // Each widget entry carries whether its reply hides while locked, so every change
                // redraws them; Never also deletes the stored lines (docs/bots-groups-skills.md §1.1a).
                if preferences.showDetails == .never {
                    BotWidgetReplyStore(defaults: shared.defaults).clearAll(at: .now)
                }
                WidgetCenter.shared.reloadTimelines(ofKind: "BotHomeWidget")
            }
            if preferences.liveActivity != oldValue.liveActivity || preferences.boardWork != oldValue.boardWork {
                (activities as? TurnActivityController)?.syncStartTokens()
            }
            #endif
        }
    }
    /// Settings → Notifications → App Icon Badge: what the badge counts (`docs/inbox.md` §5).
    var badgeMode: PushShared.BadgeMode {
        didSet {
            guard badgeMode != oldValue else { return }
            shared.badgeMode = badgeMode
            Task { await applyBadge() }
        }
    }
    /// The permission sheet (`permissionPrime`), when a trigger asked for it.
    var prime: PrimeReason?
    /// The Set Up Push sheet's gateway (`pushSetup`).
    var setupGateway: UUID?
    /// Settings → Notifications, from the system's "Hermes Notification Settings" link.
    var showSettings = false
    #if DEBUG
    /// `-HERMES_PUSH_STATE authorized,denied,askFailed,timeSensitiveOff,unreadable:<reason>,noAnswer`
    /// (`docs/development.md`): the push states a simulator or a Mac can't reach by itself, for
    /// screenshots. `authorized` reads notifications as on (with a stand-in push address on a
    /// simulator that gets none), `denied` and `askFailed` answer Turn On Notifications without
    /// asking the system, `timeSensitiveOff` reads Time Sensitive as off, `unreadable:` counts three notices
    /// that couldn't be opened (`malformed`, `noKey`, `newerVersion`, `timedOut`) and `noAnswer`
    /// has Set Up Push stop waiting at once.
    static let debugStates: Set<String> = Set(
        (UserDefaults.standard.string(forKey: "HERMES_PUSH_STATE") ?? "").split(separator: ",").map(String.init))
    private var debugUnreadableNoted = false
    /// The words of a notice `-HERMES_PUSH_OPEN answer:` posted, shown in the app too, since a
    /// simulator without a window never draws the banner (`docs/errors.md` §13.2).
    var debugPosted: PostedWords?
    struct PostedWords {
        let title: String
        let body: String
    }
    #endif
    /// Why the last Live Activity couldn't start, and its domain and code (Settings shows it).
    private(set) var activityError: (text: String, detail: Problem.Detail)?
    /// Chats the app is showing, by gateway: no banner for these (their card docks instead).
    private(set) var isActive = false
    /// A moment to ask came while the app wasn't in front: on iPhone a long reply or an
    /// approval usually lands after the person has left, which is when notifications matter.
    /// Asked when they're back.
    @ObservationIgnored private var pendingPrime: PrimeReason?
    /// Chats running a turn now (`conversation(_:working:)`).
    @ObservationIgnored var workingChats: Set<ObjectIdentifier> = []

    @ObservationIgnored let shared = PushShared.current
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var registeredAt: [UUID: Date] = [:]
    /// Checks in a row that found no plugin or failed: the next one waits longer (30 s, then
    /// doubling up to an hour). A reconnect or the Set Up sheet asks again at once.
    @ObservationIgnored private var failedChecks: [UUID: Int] = [:]
    /// Gateways whose Offline row is waiting on Check Again's reconnect (`checkAgain`): the row
    /// shows its spinner where the button was, and other checks leave it checking meanwhile.
    private(set) var checkingAgain: Set<UUID> = []
    /// Per gateway, the latest Check Again: a newer tap, leaving the page or removing the gateway
    /// moves it on, and an older wait gives up.
    @ObservationIgnored private var checkAgainGenerations: [UUID: Int] = [:]
    @ObservationIgnored private var checksAgain: [UUID: Task<Void, Never>] = [:]

    /// When a gateway whose check failed is looked at again: `registeredAt` set back so the
    /// hourly refresh comes due after the backoff.
    private func retryLater(_ id: UUID) {
        let failures = (failedChecks[id] ?? 0) + 1
        failedChecks[id] = failures
        let wait = min(3600, 30 * pow(2, Double(failures - 1)))
        registeredAt[id] = .now.addingTimeInterval(-3600 + wait)
        reschedulePeriodicWake()
    }
    @ObservationIgnored private var registering: Set<UUID> = []
    @ObservationIgnored private var wasOnline: [UUID: Bool] = [:]
    @ObservationIgnored private var facesRenderedAt: [UUID: Date] = [:]
    /// Faces written as a drawn fallback while their photo was evicted from `FaceImageCache`:
    /// not treated as fresh for 24 h, so they re-render once the photo lands.
    @ObservationIgnored private var facePhotoFallbacks: Set<String> = []
    /// What `shareBotChats` / `shareBotNames` last wrote, per gateway.
    @ObservationIgnored private var sharedBotChats: [UUID: [String: String]] = [:]
    @ObservationIgnored private var sharedBotOtherChats: [UUID: [String: String]] = [:]
    @ObservationIgnored private var sharedBotNames: [UUID: [String: String]] = [:]
    @ObservationIgnored private var cachedInstallationIDs: [UUID: String] = [:]
    @ObservationIgnored private var syncCoalescer = PushSyncCoalescer(debounceInterval: 2.0)
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var activeSyncTask: Task<Void, Never>?
    @ObservationIgnored private var syncWorker = PushSyncWorkerCoordinator()
    @ObservationIgnored private var observeTask: Task<Void, Never>?
    @ObservationIgnored private var periodicTask: Task<Void, Never>?
    @ObservationIgnored private var presenceGate = PushPresenceGate()
    @ObservationIgnored var badgeTracker = BadgeApplyTracker()
    @ObservationIgnored var unreadBuffer = UnreadSyncBuffer()
    @ObservationIgnored private var lastKeptGateways: Set<UUID>?
    #if os(iOS)
    @ObservationIgnored private var cachedWidgetDirectory: BotWidgetDirectory?
    #endif
    @ObservationIgnored private var preferenceSync: Task<Void, Never>?
    /// Per gateway, the chat its last `presence foreground` named and when.
    @ObservationIgnored private var lastPresence: [UUID: (chat: String?, at: Date)] = [:]
    #if os(macOS)
    @ObservationIgnored private var openAskedAt = Date.distantPast
    #endif
    @ObservationIgnored private var pendingResponses: [PushResponder.Response] = []
    /// The tap or link still waiting for its gateway's lists, and its generation: a newer one
    /// replaces it (`show(_:in:)`).
    @ObservationIgnored private var pendingRoute: Task<Void, Never>?
    @ObservationIgnored private var routeGeneration = 0
    /// The gateway the tap or link still deciding holds (`BotWorkspace.outsideHold`).
    @ObservationIgnored private weak var routeWorkspace: BotWorkspace?
    @ObservationIgnored private(set) var activities: AnyObject?
    /// Per gateway: the pending sweep of read chats' notifications, and reads on their way to the
    /// plugin with the flush that sends them (`PushCenter+Reading`).
    @ObservationIgnored var readSweeps: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var readQueues: [UUID: PushReadQueue] = [:]
    /// Each gateway's plugin version, as its last check answered. Kept on the device: woken in the
    /// background, the app counts before any check answers, and must name unmarked chats then too.
    @ObservationIgnored private lazy var pluginVersions: [UUID: String] =
        (UserDefaults.standard.dictionary(forKey: Self.pluginVersionsKey) as? [String: String] ?? [:])
            .reduce(into: [:]) { versions, entry in if let id = UUID(uuidString: entry.key) { versions[id] = entry.value } }
    private static let pluginVersionsKey = "push.pluginVersions"
    @ObservationIgnored var readFlushes: [UUID: (at: Date, task: Task<Void, Never>)] = [:]
    /// Gateways whose chat list was fetched since Bot Mode last connected: only then are waiting reads
    /// judged against it (a list from before the outage, or none at launch, can't say what moved).
    @ObservationIgnored var listedSinceConnect: Set<UUID> = []

    private init() {
        preferences = PushShared.current.preferences
        badgeMode = PushShared.current.badgeMode
    }

    // MARK: - Lifecycle

    /// Called once the app model exists: categories, current permission, and the APNs token.
    func attach(_ model: AppModel) {
        guard self.model == nil else { return }
        self.model = model
        UNUserNotificationCenter.current().delegate = NotificationDelegate.shared
        registerCategories()
        #if os(iOS)
        activities = TurnActivityController(center: self)
        #endif
        #if os(iOS) && DEBUG && targetEnvironment(simulator)
        // The mock relay delivers through simctl, so any address does when Apple gives none. Its
        // own task: a fresh simulator can leave the permission check below waiting.
        if Self.debugStates.contains("authorized") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                if deviceToken == nil { didRegister(deviceToken: Data(repeating: 0xAB, count: 32)) }
            }
        }
        #endif
        Task {
            await refreshAuthorization()
            #if os(iOS)
            if canNotify {
                UIApplication.shared.registerForRemoteNotifications()
            }
            #endif
            for response in pendingResponses { await PushResponder.handle(response, center: self) }
            pendingResponses.removeAll()
        }
    }

    func sceneDidBecomeActive() {
        _ = presenceGate.didBecomeActive()
        isActive = true
        badgeTracker.invalidate()
        unreadBuffer.invalidateAll()
        lastKeptGateways = nil
        refreshCachedInstallationIDs()
        Task {
            await refreshAuthorization()
            await refreshBadge()
            askIfPending()
        }
        // Chats read elsewhere while the app was away leave nothing on the Lock Screen.
        catchUpOnReads()
        startObserving()
        markDirty(.all, immediate: true)
        reschedulePeriodicWake()
        #if os(iOS)
        (activities as? TurnActivityController)?.appDidBecomeActive()
        #endif
    }

    func sceneWillResignActive() {
        // Flush pending synchronous extension/widget/unread state before the app goes inactive
        // without discarding async-only flags such as `.faces` if the app stays in front.
        flushPendingSync(extra: .syncFlushMask)
        #if os(iOS)
        (activities as? TurnActivityController)?.appWillResignActive()
        #endif
    }

    func sceneDidEnterBackground() {
        isActive = false
        _ = presenceGate.didEnterBackground()
        // Leaving while Hermes works is the moment a notification helps: ask on the way back.
        if !workingChats.isEmpty { considerAsking(.longTurn) }
        // Flush extension catalogs, names, chat maps, widget directory and unread lists immediately
        // before background suspension and `reportAway()`.
        flushPendingSync(extra: .syncFlushMask)
        _ = syncCoalescer.flushNow()
        syncWorker.cancelAll(clearPending: true)
        observeTask?.cancel()
        observeTask = nil
        periodicTask?.cancel()
        periodicTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        activeSyncTask?.cancel()
        activeSyncTask = nil
        badgeTracker.invalidate()
        cancelChecksAgain()
        #if os(iOS)
        (activities as? TurnActivityController)?.appDidEnterBackground()
        reportAway()
        #endif
    }

    /// Watches model mutations that affect push registrations, presence, Bot maps/names, Share
    /// catalog, and widgets, coalescing them through `syncCoalescer` instead of polling every 3 s.
    private func startObserving() {
        guard observeTask == nil, model != nil else { return }
        observeTask = Task { [weak self] in
            let snapshots = Observations { [weak self] () -> PushWatchInputs? in
                guard let self, let model = self.model else { return nil }
                return self.captureWatchInputs(from: model)
            }
            var previous: PushWatchInputs?
            for await current in snapshots {
                guard let self, !Task.isCancelled else { return }
                guard let current else { continue }
                defer { previous = current }
                guard let previous else { continue }
                let dirty = current.dirtyAreas(from: previous)
                let onlineChanged = Set(current.gateways.keys) != Set(previous.gateways.keys)
                    || current.gateways.contains { id, gw in previous.gateways[id]?.isOnline != gw.isOnline }
                if onlineChanged {
                    self.reschedulePeriodicWake()
                }
                for (id, gw) in current.gateways where previous.gateways[id]?.faceSignatures != gw.faceSignatures {
                    self.facesRenderedAt[id] = nil
                }
                if !dirty.isEmpty {
                    let immediate = dirty.contains(.presence) || onlineChanged
                    self.markDirty(dirty, immediate: immediate)
                }
            }
        }
    }

    private func refreshCachedInstallationIDs() {
        cachedInstallationIDs = Dictionary(
            shared.gateways.map { ($0.value.appID, $0.key) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func captureWatchInputs(from model: AppModel) -> PushWatchInputs {
        let installationsByAppID = cachedInstallationIDs
        #if os(iOS)
        let visible = visibleChats
        #endif
        var gateways: [UUID: PushWatchInputs.GatewaySnapshot] = [:]
        for workspace in model.workspaces.values {
            let id = workspace.id
            let roster = workspace.roster
            let isOnline = roster?.state.isOnline ?? false
            var visibleBots: [PushWatchInputs.BotEntry] = []
            var botNames: [String: String] = [:]
            var faceSignatures: [String: Int] = [:]
            if let roster {
                for profile in roster.profiles {
                    botNames[profile.name] = profile.title
                    let appearance = roster.appearance(for: profile)
                    var faceHasher = Hasher()
                    faceHasher.combine(appearance.look)
                    faceHasher.combine(appearance.imageURL)
                    faceSignatures[profile.name] = faceHasher.finalize()
                }
                for bot in roster.visibleBots {
                    let faceMood = roster.faceMood(for: bot.name)
                    let appearance = roster.appearance(for: bot)
                    var widgetHasher = Hasher()
                    widgetHasher.combine(faceMood)
                    widgetHasher.combine(appearance.look)
                    widgetHasher.combine(appearance.imageURL != nil)
                    visibleBots.append(PushWatchInputs.BotEntry(
                        name: bot.name,
                        title: bot.title,
                        canonicalSessionID: bot.canonicalSession?.resolvedID ?? bot.canonicalSession?.id,
                        chatActivity: bot.chatActivity,
                        isDefault: bot.isDefault,
                        widgetSignature: widgetHasher.finalize()
                    ))
                }
            }
            let recentSessions = workspace.sessions.lazy.filter { !$0.archived }.prefix(25).map { session in
                PushWatchInputs.SessionEntry(
                    stableID: session.stableID,
                    title: session.title,
                    preview: session.preview,
                    updatedAt: session.lastActive ?? session.startedAt
                )
            }
            let visibleChat: String?
            #if os(iOS)
            visibleChat = gatewayStates[id]?.isOn == true ? visible.ids(on: id).first : nil
            #else
            visibleChat = nil
            #endif
            gateways[id] = PushWatchInputs.GatewaySnapshot(
                id: id,
                name: workspace.bot.name,
                isOnline: isOnline,
                isConnected: roster?.isConnected ?? false,
                hasBackend: workspace.bot.backend != nil,
                sessionChatStreaming: workspace.capabilities?.features.sessionChatStreaming ?? false,
                installationID: installationsByAppID[id],
                visibleBots: visibleBots,
                botNames: botNames,
                botChats: roster?.botChats ?? [:],
                botOtherChats: roster?.botOtherChats ?? [:],
                faceSignatures: faceSignatures,
                recentSessions: Array(recentSessions),
                visibleChat: visibleChat
            )
        }
        return PushWatchInputs(
            selectedBotID: model.selectedBotID,
            gatewayOrder: model.bots.map(\.id),
            gateways: gateways
        )
    }

    /// Marks areas dirty and schedules a coalesced sync (2 s debounce, or immediate when requested).
    func markDirty(_ areas: PushSyncCoalescer.Dirty, immediate: Bool = false) {
        guard !areas.isEmpty else { return }
        if !presenceGate.isActive {
            if areas.contains(.unread), flushUnreadSync() {
                Task { [weak self] in await self?.applyBadge() }
            }
            return
        }
        let generation = presenceGate.generation
        if immediate {
            let due = syncCoalescer.flushNow().union(areas)
            debounceTask?.cancel()
            debounceTask = nil
            enqueueSync(due, generation: generation)
            return
        }
        _ = syncCoalescer.markDirty(areas, now: .now)
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            guard let self else { return }
            let delay = self.syncCoalescer.debounceInterval
            try? await Task.sleep(for: .seconds(delay), tolerance: .seconds(delay * 0.2))
            guard !Task.isCancelled, self.presenceGate.canSendForeground(for: generation) else { return }
            self.debounceTask = nil
            let due = self.syncCoalescer.takeDue(now: .now)
            if !due.isEmpty { self.enqueueSync(due, generation: generation) }
        }
    }

    private func enqueueSync(_ due: PushSyncCoalescer.Dirty, generation: Int) {
        guard !due.isEmpty, presenceGate.canSendForeground(for: generation) else { return }
        switch syncWorker.enqueue(due, generation: generation) {
        case .coalescedIntoActive:
            return
        case .start(let workerID, let cancellingPrevious):
            if cancellingPrevious {
                activeSyncTask?.cancel()
            }
            activeSyncTask = Task { [weak self] in
                defer {
                    if let self {
                        self.syncWorker.finish(workerID: workerID)
                        if !self.syncWorker.isRunning {
                            self.activeSyncTask = nil
                        }
                    }
                }
                while let self, !Task.isCancelled, self.presenceGate.canSendForeground(for: generation) {
                    guard let batch = self.syncWorker.takeBatch(for: workerID) else { break }
                    await self.runSync(batch, generation: generation)
                }
            }
        }
    }

    /// Synchronous immediate flush used right before background suspension or resignation so
    /// extensions see the latest Bot names, chat maps, unread lists, catalog, and widget directory.
    private func flushPendingSync(extra: PushSyncCoalescer.Dirty = []) {
        let dirty = syncCoalescer.flushSync(.syncFlushMask).union(extra.intersection(.syncFlushMask))
        if syncCoalescer.pending.isEmpty {
            debounceTask?.cancel()
            debounceTask = nil
        }
        guard let model, !dirty.isEmpty || unreadBuffer.hasPending else { return }
        if dirty.contains(.botNames) {
            for workspace in model.workspaces.values where workspace.roster?.state.isOnline == true {
                shareBotNames(of: workspace)
            }
        }
        if dirty.contains(.botChats) {
            for workspace in model.workspaces.values where workspace.roster?.state.isOnline == true {
                shareBotChats(of: workspace)
            }
        }
        if dirty.contains(.unread) || unreadBuffer.hasPending {
            if flushUnreadSync() {
                #if os(macOS)
                let badge = shared.badge
                let label = badge > 0 ? "\(badge)" : nil
                if badgeTracker.shouldApply(badge) || NSApp.dockTile.badgeLabel != label {
                    let gen = badgeTracker.beginApply()
                    NSApp.dockTile.badgeLabel = label
                    badgeTracker.didApply(badge, generation: gen)
                }
                #else
                Task { [weak self] in await self?.applyBadge() }
                #endif
            }
        }
        if dirty.contains(.catalog) { syncCatalogIfChanged(from: model) }
        #if os(iOS)
        if dirty.contains(.widgetDirectory) { syncWidgetDirectoryIfChanged(from: model) }
        #endif
    }

    @discardableResult
    private func flushUnreadSync() -> Bool {
        unreadBuffer.flush(into: shared)
    }

    /// Arms or cancels the periodic maintenance sleep to match the nearest eligible deadline
    /// (`PushPeriodicSchedule`). Called on activation and whenever gateway connectivity, check
    /// results/retries, token availability, face fallbacks, or presence state changes.
    private func reschedulePeriodicWake() {
        periodicTask?.cancel()
        periodicTask = nil
        guard presenceGate.isActive, model != nil else { return }
        guard nextPeriodicInterval() != nil else { return }
        let generation = presenceGate.generation
        periodicTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.presenceGate.canSendForeground(for: generation) {
                guard let wait = self.nextPeriodicInterval() else {
                    self.periodicTask = nil
                    return
                }
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(min(5, wait * 0.15)))
                guard !Task.isCancelled, self.presenceGate.canSendForeground(for: generation) else { return }
                await self.runPeriodicMaintenance(generation: generation)
            }
        }
    }

    private func nextPeriodicInterval(now: Date = .now) -> Double? {
        guard let model else { return nil }
        let gateways: [PushPeriodicSchedule.Gateway] = model.workspaces.values.map { workspace in
            let id = workspace.id
            let prefix = "\(id.uuidString):"
            let hasFallbacks = facePhotoFallbacks.contains { $0.hasPrefix(prefix) }
            let roster = workspace.roster
            let isOnline = roster?.state.isOnline == true && roster?.stop != .refused && roster?.stop != .tokenWithheld
            return PushPeriodicSchedule.Gateway(
                id: id,
                isOnline: isOnline,
                isOn: gatewayStates[id]?.isOn == true,
                isRegistering: registering.contains(id),
                registeredAt: registeredAt[id],
                facesRenderedAt: facesRenderedAt[id],
                hasFacePhotoFallbacks: hasFallbacks,
                lastPresenceAt: lastPresence[id]?.at
            )
        }
        #if os(iOS)
        let platform: PushPeriodicSchedule.Platform = .iOS(hasDeviceToken: deviceToken != nil)
        #else
        let platform: PushPeriodicSchedule.Platform = .macOS(openAskedAt: openAskedAt)
        #endif
        return PushPeriodicSchedule.nextDelay(gateways: gateways, platform: platform, now: now)
    }

    private func runPeriodicMaintenance(generation: Int) async {
        guard presenceGate.canSendForeground(for: generation) else { return }
        var dirty: PushSyncCoalescer.Dirty = [.gateways]
        if !facePhotoFallbacks.isEmpty { dirty.insert(.faces) }
        #if os(iOS)
        dirty.insert(.presence)
        #endif
        await runSync(dirty, generation: generation)
        guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
        #if os(macOS)
        let hasOnlineEnabled = model?.workspaces.values.contains {
            gatewayStates[$0.id]?.isOn == true && $0.roster?.state.isOnline == true
        } ?? false
        if hasOnlineEnabled, Date.now.timeIntervalSince(openAskedAt) >= PushPeriodicSchedule.macBadgeRefreshInterval {
            await refreshBadge()
        }
        #endif
    }

    private func runSync(_ dirty: PushSyncCoalescer.Dirty, generation: Int) async {
        guard let model, presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
        if dirty.contains(.gateways) || dirty.contains(.faces) || dirty.contains(.botChats) || dirty.contains(.botNames) {
            for workspace in model.workspaces.values {
                guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
                // A gateway that just came back (restarted, or the network returned) hears from us again.
                let online = workspace.roster?.state.isOnline ?? false
                if online, wasOnline[workspace.id] == false {
                    registeredAt[workspace.id] = nil
                    failedChecks[workspace.id] = nil
                    #if os(iOS)
                    // Its open requests now, not at the next presence 50 s on: a quick look shouldn't leave a
                    // count from hours ago on the icon.
                    lastPresence[workspace.id] = nil
                    #endif
                }
                wasOnline[workspace.id] = online
                if (dirty.contains(.botNames) || dirty.contains(.botChats) || dirty.contains(.faces)), online {
                    shareBotNames(of: workspace)
                }
                if dirty.contains(.botChats), online { shareBotChats(of: workspace) }
                // Every online gateway, push on or off: the share sheet shows the same faces (docs/composer.md §8.2).
                let prefix = "\(workspace.id.uuidString):"
                let hasFallbacks = facePhotoFallbacks.contains { $0.hasPrefix(prefix) }
                if dirty.contains(.faces), online,
                   facesRenderedAt[workspace.id].map({ Date.now.timeIntervalSince($0) > 600 }) ?? true
                    || hasFallbacks {
                    renderFaces(for: workspace)
                }
                if dirty.contains(.gateways) {
                    let stale = registeredAt[workspace.id].map { Date.now.timeIntervalSince($0) > 3600 } ?? true
                    if stale, !registering.contains(workspace.id) {
                        await check(workspace)
                        guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
                    }
                }
            }
        }
        guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
        if dirty.contains(.unread) || unreadBuffer.hasPending {
            if flushUnreadSync() {
                await applyBadge()
                guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
            }
        }
        if dirty.contains(.catalog) { syncCatalogIfChanged(from: model) }
        #if os(iOS)
        if dirty.contains(.widgetDirectory) { syncWidgetDirectoryIfChanged(from: model) }
        if dirty.contains(.presence) {
            guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
            // Each gateway hears the chat open on it in a visible scene, or none: two scenes on two
            // gateways each have theirs on screen.
            let visible = visibleChats
            var due: [UUID: String?] = [:]
            for workspace in model.workspaces.values where gatewayStates[workspace.id]?.isOn == true && workspace.roster?.state.isOnline == true {
                let id = workspace.id
                let chat = visible.ids(on: id).first
                if let last = lastPresence[id], last.chat == chat, Date.now.timeIntervalSince(last.at) <= 50 { continue }
                due[id] = .some(chat)
            }
            if !due.isEmpty { await reportPresence(due, generation: generation) }
        }
        #endif
    }

    private func syncCatalogIfChanged(from model: AppModel) {
        let digest = captureWatchInputs(from: model).catalogDigest()
        guard syncCoalescer.needsSync(digest: digest, for: "catalog") else { return }
        ShareInbox.shared.syncCatalog(from: model)
        syncCoalescer.recordSynced(digest: digest, for: "catalog")
    }

    // MARK: - Permission

    func refreshAuthorization() async {
        #if DEBUG
        // Before the system's answer too: a fresh simulator can take its time with it.
        applyDebugStates()
        #endif
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorization = settings.authorizationStatus
        timeSensitive = settings.timeSensitiveSetting
        #if os(iOS)
        showPreviews = settings.showPreviewsSetting
        #endif
        #if DEBUG
        applyDebugStates()
        #endif
        unreadable = shared.unreadableNotices
        reschedulePeriodicWake()
    }

    #if DEBUG
    private func applyDebugStates() {
        if Self.debugStates.contains("authorized") { authorization = .authorized }
        if Self.debugStates.contains("timeSensitiveOff") { timeSensitive = .disabled }
        if !debugUnreadableNoted, let reason = Self.debugStates.lazy.compactMap({ $0.hasPrefix("unreadable:") ? PushShared.UnreadableNotices.Reason(rawValue: String($0.dropFirst("unreadable:".count))) : nil }).first {
            debugUnreadableNoted = true
            for _ in 0..<3 { shared.noteUnreadable(reason, version: reason == .newerVersion ? 2 : 1) }
        }
        unreadable = shared.unreadableNotices
    }
    #endif

    /// Check Again on the unreadable notices row: forgets the count and checks every gateway
    /// again, which sends this device's keys to the ones that lost them.
    func checkUnreadableAgain() {
        shared.clearUnreadable()
        unreadable = nil
        guard let model else { return }
        for id in model.workspaces.keys { Task { [weak self] in await self?.recheck(id) } }
    }

    /// Turn On Notifications. Time Sensitive comes from the entitlement, not an option here
    /// (`UNAuthorizationOptionTimeSensitive` only ever worked in iOS 15.0).
    /// Asks the system for notifications. Nil when they're on; otherwise why not, and the
    /// permission sheet stays open on it (`docs/errors.md` §12 perm.notificationsPrime).
    @discardableResult
    func requestAuthorization() async -> Problem? {
        let granted: Bool
        var failure: (any Error)?
        do {
            #if DEBUG
            if Self.debugStates.contains("askFailed") {
                throw NSError(domain: UNErrorDomain, code: UNError.Code.notificationsNotAllowed.rawValue)
            }
            if Self.debugStates.contains("denied") {
                await refreshAuthorization()
                return .notificationsOff
            }
            #endif
            granted = try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge, .providesAppNotificationSettings])
        } catch {
            Self.logQuiet("notification permission", error)
            failure = error
            granted = false
        }
        await refreshAuthorization()
        #if os(iOS)
        if granted { UIApplication.shared.registerForRemoteNotifications() }
        #endif
        if granted {
            prime = nil
            return nil
        }
        if let failure, authorization == .notDetermined { return .notificationsAskFailed(failure) }
        return .notificationsOff
    }

    /// A moment worth asking in: the first approval, a turn that ran over 30 s, or leaving while
    /// one runs. Never at launch; away from the app, on the way back. After Not Now, once more a
    /// week later, then only from Settings.
    func considerAsking(_ reason: PrimeReason) {
        guard authorization == .notDetermined, prime == nil else { return }
        // Never during onboarding: setup after pairing is on screen.
        guard model?.setupGatewayID == nil else { return }
        let defaults = shared.defaults
        let declines = defaults.integer(forKey: "push.primeDeclines")
        guard declines < 2 else { return }
        if let snoozed = defaults.object(forKey: "push.primeSnoozedUntil") as? Date, snoozed > .now { return }
        // Not during a call either: the sheet would push the call's screen away (`docs/voice.md` §4).
        guard isInFront, !TalkCenter.shared.isActive else {
            pendingPrime = pendingPrime ?? reason
            return
        }
        prime = reason
    }

    /// Back in front with a moment saved: ask, once the app has settled.
    private func askIfPending() {
        guard let reason = pendingPrime else { return }
        pendingPrime = nil
        Task {
            try? await Task.sleep(for: .seconds(1))
            considerAsking(reason)
        }
    }

    /// The scene's phase, or on iPhone the app's own state: a launch straight into the
    /// foreground may not report a phase change.
    private var isInFront: Bool {
        #if os(iOS)
        isActive || UIApplication.shared.applicationState == .active
        #else
        isActive
        #endif
    }

    func notNow() {
        let defaults = shared.defaults
        defaults.set(defaults.integer(forKey: "push.primeDeclines") + 1, forKey: "push.primeDeclines")
        defaults.set(Date.now.addingTimeInterval(7 * 86_400), forKey: "push.primeSnoozedUntil")
        prime = nil
    }

    var isDenied: Bool { authorization == .denied }

    var canNotify: Bool {
        #if os(iOS)
        authorization == .authorized || authorization == .provisional || authorization == .ephemeral
        #else
        authorization == .authorized || authorization == .provisional
        #endif
    }

    /// Settings → Hermes → Notifications.
    func openSystemSettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
            UIApplication.shared.open(url)
        }
        #else
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    // MARK: - Device

    func didRegister(deviceToken data: Data) {
        let token = data.map { String(format: "%02x", $0) }.joined()
        tokenError = nil
        guard token != deviceToken else { return }
        deviceToken = token
        registeredAt.removeAll()  // a new token: every gateway needs it
        markDirty([.gateways, .presence], immediate: true)
        reschedulePeriodicWake()
    }

    func didFailToRegister(_ error: any Error) {
        tokenError = Problem.pushAddressFailed(error)
    }

    /// Why this device isn't on a gateway's list, for its row.
    private var notRegisteredReason: String {
        if authorization == .notDetermined { return String(localized: "Notifications aren't on for Hermes yet: turn them on above.") }
        if !canNotify { return String(localized: "Notifications are off for Hermes on this device.") }
        if let tokenError { return tokenError.text }
        return String(localized: "Waiting for Apple to give this device a push address.")
    }

    /// `development` (the sandbox) or `production`, from the provisioning profile's APNs entitlement.
    static var apnsEnvironment: String {
        #if targetEnvironment(simulator)
        return "development"
        #else
        // A profile that can't be read falls back to the environment this kind of build signs for.
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .isoLatin1),
           let start = text.range(of: "<plist"), let end = text.range(of: "</plist>"),
           let plist = try? PropertyListSerialization.propertyList(from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil) as? [String: Any],
           let entitlements = plist["Entitlements"] as? [String: Any],
           let environment = entitlements["aps-environment"] as? String {
            return environment
        }
        #if DEBUG
        return "development"
        #else
        return "production"
        #endif
        #endif
    }

    // MARK: - Gateways

    /// Registers this device with a gateway's plugin (iPhone), or checks the plugin is there (Mac).
    func check(_ workspace: BotWorkspace) async {
        let id = workspace.id
        // One rule for every path that checks (the page, the hourly refresh, a new push address, the
        // gateway coming back, a read on the Mac): a gateway the person stopped never gets this device
        // back on its own.
        #if os(iOS)
        let rule = shared.gatewayCheck(appID: id, hasToken: deviceToken != nil, canNotify: canNotify)
        #else
        let rule = shared.gatewayCheck(appID: id)
        #endif
        if rule == .stopped {
            gatewayStates[id] = .stopped
            registeredAt[id] = .now
            failedChecks[id] = nil
            #if os(iOS)
            await keepOff(workspace)
            #endif
            return
        }
        guard let roster = workspace.roster else {
            gatewayStates[id] = .needsBackend
            return
        }
        if roster.stop == .refused || roster.stop == .tokenWithheld {
            // Bot Mode waits for the person to sign in again; push can't reach the plugin until then.
            gatewayStates[id] = .needsSignIn
            return
        }
        guard roster.state.isOnline else {
            // A stopped row Set Up just took back says offline too, so Set Up Push can close on it.
            // A row waiting on Check Again's reconnect stays checking until its wait ends.
            let replaceable = gatewayStates[id] == nil || gatewayStates[id] == .needsSignIn
                || (gatewayStates[id] == .checking && !checkingAgain.contains(id))
                || (gatewayStates[id] == .stopped && !shared.isPushStopped(appID: id))
            if replaceable { gatewayStates[id] = .offline }
            return
        }
        registering.insert(id)
        defer {
            registering.remove(id)
            reschedulePeriodicWake()
        }
        if gatewayStates[id] != .on(relay: .ok) { gatewayStates[id] = .checking }
        let client = AppPushClient { method, params in try await roster.request(method, params, timeout: .seconds(20)) }
        do {
            #if os(iOS)
            if let token = deviceToken, rule == .register {
                // Sealed to a key of this installation's own (`PushShared` device keys): asked for
                // first when this device doesn't know which installation the gateway is.
                var installation = installationID(for: id)
                if installation == nil { installation = try await client.status(deviceID: shared.deviceID).installationID }
                let own = try installation.flatMap { $0.isEmpty ? nil : try shared.deviceKey(installation: $0, create: true) }
                let key: PushDeviceKey
                if let own { key = own } else if let legacy = try shared.legacyKey(create: true) { key = legacy } else {
                    retryLater(id)
                    return
                }
                var registration = try await client.register(device(token: token, key: key), preferences: preferences)
                if !registration.installationID.isEmpty, registration.installationID != installation,
                   let right = try shared.deviceKey(installation: registration.installationID, create: true) {
                    // Another installation than this device thought: once more with its own key.
                    registration = try await client.register(device(token: token, key: right), preferences: preferences)
                }
                if stoppedMeanwhile(id) {
                    // Stop Notifications while the register was on its way: the stop wins. A failed
                    // unregister is only logged: the gateway drops this device at its next send,
                    // when the relay says the address is off its list.
                    do {
                        _ = try await client.unregister(deviceID: shared.deviceID)
                    } catch {
                        let failure = error as NSError
                        Self.log.error("unregister after a stop failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
                    }
                    return
                }
                let previousInstallation = cachedInstallationIDs[id] ?? installationID(for: id)
                shared.remember(installationID: registration.installationID, appID: id, name: workspace.bot.name)
                cachedInstallationIDs[id] = registration.installationID
                if previousInstallation != registration.installationID {
                    syncCoalescer.invalidate(surface: "catalog")
                    if presenceGate.isActive { markDirty(.catalog) }
                }
                if !registration.installationID.isEmpty { shared.registeredOwnKey(installation: registration.installationID) }
                notePluginVersion(registration.version, of: workspace)
                registerCategories()
                gatewayStates[id] = .on(relay: registration.relay)
                (activities as? TurnActivityController)?.syncStartTokens(resending: id)
                renderFaces(for: workspace)
                if presenceGate.isActive, lastPresence[id] == nil {
                    markDirty(.presence, immediate: true)
                }
            } else {
                let status = try await client.status(deviceID: shared.deviceID)
                if stoppedMeanwhile(id) { return }
                if let installation = status.installationID {
                    let previousInstallation = cachedInstallationIDs[id] ?? installationID(for: id)
                    shared.remember(installationID: installation, appID: id, name: workspace.bot.name)
                    cachedInstallationIDs[id] = installation
                    if previousInstallation != installation {
                        syncCoalescer.invalidate(surface: "catalog")
                        if presenceGate.isActive { markDirty(.catalog) }
                    }
                }
                notePluginVersion(status.version, of: workspace)
                // The plugin is there, but without permission or a push address this iPhone can't
                // register: that isn't "Push on" (`docs/setup.md` §4.13).
                if status.registered, canNotify {
                    gatewayStates[id] = .on(relay: status.relay)
                    (activities as? TurnActivityController)?.syncStartTokens()
                    if presenceGate.isActive, deviceToken != nil, lastPresence[id] == nil {
                        markDirty(.presence, immediate: true)
                    }
                } else {
                    gatewayStates[id] = .notRegistered(notRegisteredReason)
                }
            }
            #else
            let status = try await client.status(deviceID: shared.deviceID)
            if stoppedMeanwhile(id) { return }
            // Its open requests count in the Dock badge, as on the iPhone: they're kept by installation.
            if let installation = status.installationID {
                let previousInstallation = cachedInstallationIDs[id] ?? installationID(for: id)
                shared.remember(installationID: installation, appID: id, name: workspace.bot.name)
                cachedInstallationIDs[id] = installation
                if previousInstallation != installation {
                    syncCoalescer.invalidate(surface: "catalog")
                    if presenceGate.isActive { markDirty(.catalog) }
                }
                shared.recordOpen(status.open, gateway: installation)
                if let reads = status.reads { followReads(reads, in: workspace) }
                await applyBadge()
            }
            gatewayStates[id] = .on(relay: status.relay)
            #endif
            registeredAt[id] = .now
            failedChecks[id] = nil
        } catch AppPushClient.Failure.notInstalled {
            if stoppedMeanwhile(id) { return }
            gatewayStates[id] = .notInstalled
            retryLater(id)
        } catch let failure as AppPushClient.Failure {
            if stoppedMeanwhile(id) { return }
            gatewayStates[id] = .failed(Problem.pushCheckFailed(
                failure, version: pluginVersions[id], in: workspace.problemContext(for: failure)))
            retryLater(id)
        } catch {
            // A socket, timeout or URL error: its short cause, never the system's text (§13.1).
            if stoppedMeanwhile(id) { return }
            gatewayStates[id] = .failed(Problem.pushCheckFailed(
                error, version: pluginVersions[id], in: workspace.problemContext(for: error)))
            retryLater(id)
        }
    }

    /// Stop Notifications while a check waited on the gateway: the row stays stopped, whatever the
    /// check found. The check reads the stop once, before it starts.
    private func stoppedMeanwhile(_ id: UUID) -> Bool {
        guard shared.isPushStopped(appID: id) else { return false }
        gatewayStates[id] = .stopped
        registeredAt[id] = .now
        failedChecks[id] = nil
        return true
    }

    /// Whether the app names this gateway's never-marked chats to the service extension, which then
    /// doesn't count them (`AppPushClient.namesUnmarked`): only when its plugin doesn't count them either.
    func namesUnmarked(_ id: UUID) -> Bool {
        AppPushClient.namesUnmarked(pluginVersion: pluginVersions[id])
    }

    /// Whether this gateway's plugin starts Board work's Live Activity by push (§4.3).
    func startsBoardWork(_ id: UUID) -> Bool {
        AppPushClient.startsBoardWork(pluginVersion: pluginVersions[id])
    }

    /// Whether Settings offers this gateway's plugin update for Board work: its plugin is older
    /// and the app has a newer one to install (§5).
    func offersBoardWorkUpdate(_ id: UUID) -> Bool {
        AppPushClient.offersBoardWorkUpdate(installed: pluginVersions[id])
    }

    /// A newer or older plugin than last time: what the extension counts follows it.
    private func notePluginVersion(_ version: String?, of workspace: BotWorkspace) {
        guard pluginVersions[workspace.id] != version else { return }
        pluginVersions[workspace.id] = version
        savePluginVersions()
        workspace.unread.update()
    }

    private func savePluginVersions() {
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: pluginVersions.map { ($0.key.uuidString, $0.value) }),
                                  forKey: Self.pluginVersionsKey)
    }

    /// Checks one gateway now (the Set Up Push sheet polls this).
    func recheck(_ id: UUID) async {
        guard let workspace = model?.workspaces[id] else { return }
        registeredAt[id] = nil
        failedChecks[id] = nil
        await check(workspace)
    }

    /// Check Again on a gateway's row (`docs/notifications.md` §5). Offline asks the gateway's
    /// connection to come back now, then checks once it's back or the wait ends; Failed and Not
    /// registered check at once. A Bot Mode stop is never lifted here: that is Bot Mode's own
    /// Check Again, after the person fixes its sign-in or address.
    func checkAgain(_ id: UUID) {
        guard let workspace = model?.workspaces[id] else { return }
        let row: PushShared.CheckAgain.Row
        switch gatewayStates[id] {
        case .offline?: row = .offline
        case .failed?: row = .failed
        // A relay that's down or unchecked: the plugin answered, so ask it again at once.
        case .on(relay: let relay)? where relay != .ok: row = .failed
        case .notRegistered?: row = .notRegistered
        default: return
        }
        let generation = (checkAgainGenerations[id] ?? 0) + 1
        checkAgainGenerations[id] = generation
        checksAgain[id]?.cancel()
        // A check already on its way isn't cancelled: a cancelled request would read as a failure.
        guard let roster = workspace.roster else {
            Task { [weak self] in await self?.recheck(id) }
            return
        }
        switch PushShared.CheckAgain.decide(row: row, link: Self.link(of: roster)) {
        case .recheck, .leaveStop:
            // Asks nothing of a stopped connection: the check only reads it, and shows the stop.
            Task { [weak self] in await self?.recheck(id) }
        case .reconnectFirst:
            gatewayStates[id] = .checking
            checkingAgain.insert(id)
            // Skips the backoff; does nothing while Bot Mode is stopped or a socket is on its way.
            roster.retryNow()
            checksAgain[id] = Task { [weak self] in await self?.waitForReconnect(id, generation: generation) }
        }
    }

    private static func link(of roster: BotRoster) -> PushShared.CheckAgain.Link {
        if roster.stop != nil { return .stopped }
        return roster.state.isOnline ? .online : .down
    }

    /// Looks at the connection every quarter second until it's back, Bot Mode stops or the wait
    /// ends, then checks: a gateway still down reads Offline again.
    private func waitForReconnect(_ id: UUID, generation: Int) async {
        let clock = ContinuousClock()
        let started = clock.now
        while !Task.isCancelled {
            // A removed gateway has moved its generation on already; nil here is the same give-up.
            let link = model?.workspaces[id]?.roster.map(Self.link) ?? .stopped
            switch PushShared.CheckAgain.step(generation: generation, current: checkAgainGenerations[id] ?? 0,
                                              link: link, waited: clock.now - started) {
            case .giveUp:
                return
            case .wait:
                try? await Task.sleep(for: .milliseconds(250))
            case .check:
                checkingAgain.remove(id)
                checksAgain[id] = nil
                // The tick may have checked as the connection came back: that check answers.
                if !registering.contains(id), gatewayStates[id] == .checking { await recheck(id) }
                return
            }
        }
        endCheckAgain(id, generation: generation)
    }

    /// A Check Again wait that was cancelled: the row goes back to the state the next check finds.
    private func endCheckAgain(_ id: UUID, generation: Int) {
        guard checkAgainGenerations[id] == generation, checkingAgain.remove(id) != nil else { return }
        checksAgain[id] = nil
        if gatewayStates[id] == .checking { gatewayStates[id] = .offline }
    }

    /// Leaving the Notifications page or the app: no Check Again goes on checking behind it. The
    /// connection's own reconnect and the tick still turn a row on when the gateway is back.
    func cancelChecksAgain() {
        for id in checksAgain.keys {
            checkAgainGenerations[id, default: 0] += 1
            if checkingAgain.remove(id) != nil, gatewayStates[id] == .checking { gatewayStates[id] = .offline }
        }
        checksAgain.values.forEach { $0.cancel() }
        checksAgain = [:]
    }

    /// Set Up on a gateway this device stopped: the next check puts it back on the gateway's list.
    func resumeNotifications(_ id: UUID) {
        shared.resumePush(appID: id)
        registeredAt[id] = nil
        reschedulePeriodicWake()
    }

    #if os(iOS)
    /// A stop made while the gateway was away never reached it: when the plugin still lists this
    /// device, it hears the `unregister` again. The Mac needs none: it never registers, so no plugin
    /// lists it.
    private func keepOff(_ workspace: BotWorkspace) async {
        guard let roster = workspace.roster, roster.state.isOnline else { return }
        let client = AppPushClient { try await roster.request($0, $1, timeout: .seconds(20)) }
        // Either call failing leaves the stop for the next time the gateway connects; the row already
        // says Stopped, which is what the person asked for.
        let status: AppPushClient.Status
        do {
            status = try await client.status(deviceID: shared.deviceID)
        } catch {
            Self.logQuiet("keeping push off", error)
            return
        }
        // Set Up while the status was on its way: the device goes back on, not off.
        guard status.registered, shared.isPushStopped(appID: workspace.id) else { return }
        do {
            _ = try await client.unregister(deviceID: shared.deviceID)
        } catch {
            Self.logQuiet("keeping push off", error)
        }
    }

    private func device(token: String, key: PushDeviceKey) -> AppPushClient.Device {
        var simulator: String?
        #if targetEnvironment(simulator)
        simulator = ProcessInfo.processInfo.environment["SIMULATOR_UDID"]
        #endif
        let info = Bundle.main.infoDictionary
        return AppPushClient.Device(
            id: shared.deviceID, token: token, topic: Bundle.main.bundleIdentifier ?? "",
            environment: Self.apnsEnvironment, publicKey: key.publicKeyBase64,
            platform: UIDevice.current.userInterfaceIdiom == .pad ? "ipados" : "ios",
            name: UIDevice.current.name,
            appVersion: "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))",
            simulator: simulator
        )
    }
    #endif

    /// The gateway was removed from the app: forget this device there too.
    func forget(_ workspace: BotWorkspace) {
        leave(workspace, removed: true)
    }

    /// Stop Notifications on the gateway's page: this device leaves its push list, and the gateway
    /// stays in the app.
    func stopNotifications(from workspace: BotWorkspace) {
        leave(workspace, removed: false)
    }

    private func leave(_ workspace: BotWorkspace, removed: Bool) {
        let deviceID = shared.deviceID
        checkAgainGenerations[workspace.id, default: 0] += 1
        checksAgain.removeValue(forKey: workspace.id)?.cancel()
        checkingAgain.remove(workspace.id)
        if let roster = workspace.roster, roster.state.isOnline {
            Task {
                do {
                    _ = try await AppPushClient { try await roster.request($0, $1) }.unregister(deviceID: deviceID)
                } catch {
                    // Kept off anyway: a stop is sent again when the gateway is next online
                    // (`keepOff`), and a removed gateway drops this device at its next send.
                    Self.logQuiet("leaving push", error)
                }
            }
        }
        if removed {
            #if os(iOS)
            BotWidgetReplyStore(defaults: shared.defaults).forget(gateway: workspace.id)
            let store = BotWidgetDirectoryStore(defaults: shared.defaults)
            var directory = cachedWidgetDirectory ?? store.read()
            let removed = Set((directory.bots.map(\.target) + (directory.retiredBots ?? []).map(\.target))
                .filter { $0.gatewayID == workspace.id })
            let oldDefault = directory.defaultBot(lastGateway: directory.lastGateway)?.target
            directory.forget(gateway: workspace.id)
            cachedWidgetDirectory = directory
            store.write(directory)
            syncCoalescer.invalidate(surface: "widgetDirectory")
            reloadBotWidgets(changed: removed, oldDefault: oldDefault,
                             newDefault: directory.defaultBot(lastGateway: directory.lastGateway)?.target)
            #endif
            syncCoalescer.invalidate(surface: "catalog")
            unreadBuffer.remove(gateway: workspace.id)
            sharedBotNames[workspace.id] = nil
            sharedBotChats[workspace.id] = nil
            sharedBotOtherChats[workspace.id] = nil
            shared.forget(appID: workspace.id)
        } else {
            // The stop holds on every device until Set Up (`docs/notifications.md` §1.2).
            shared.stopPush(appID: workspace.id)
        }
        lastKeptGateways = nil
        cachedInstallationIDs[workspace.id] = nil
        badgeTracker.invalidate()
        forgetReads(of: workspace.id)
        pluginVersions[workspace.id] = nil
        savePluginVersions()
        // A stopped gateway keeps its row, stopped, with Set Up to come back.
        gatewayStates[workspace.id] = removed ? nil : .stopped
        registerCategories()
        reschedulePeriodicWake()
        #if os(macOS)
        // The Dock takes the new count in the same turn when a gateway is removed or stops
        // notifications: the task below runs only once the change and the redraw it starts are done,
        // more than a second later after a removal (docs/notifications.md §2).
        let badge = shared.badge
        let gen = badgeTracker.beginApply()
        NSApp.dockTile.badgeLabel = badge > 0 ? "\(badge)" : nil
        badgeTracker.didApply(badge, generation: gen)
        #if DEBUG
        ConnectionLog.logger.notice("badge: set \(badge, privacy: .public) (Dock, gateway left)")
        #endif
        #endif
        // Its count leaves the icon and the Dock now, not at the next activation, push or 30 s check.
        // The badge is set once the removal is done, with the gateway out of the app's list.
        Task { await applyBadge() }
    }

    /// Push on, out of the gateways the app knows.
    var enabledGatewayCount: Int { gatewayStates.values.filter(\.isOn).count }

    private func schedulePreferenceSync() {
        preferenceSync?.cancel()
        preferenceSync = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, let model else { return }
            let deviceID = shared.deviceID
            for workspace in model.workspaces.values where gatewayStates[workspace.id]?.isOn == true {
                guard let roster = workspace.roster, roster.state.isOnline else { continue }
                do {
                    _ = try await AppPushClient { try await roster.request($0, $1) }.setPreferences(preferences, deviceID: deviceID)
                } catch {
                    // The preferences go again with the next registration, so a missed sync heals
                    // the next time this gateway is checked.
                    Self.logQuiet("push preferences", error)
                }
            }
        }
    }

    // MARK: - Categories

    /// The base categories plus one set per gateway slot, whose hidden-preview text names it.
    func registerCategories(questionChoices: [String: [String]] = [:]) {
        var slots: [Int: String] = [:]
        for gateway in shared.gateways.values {
            if let slot = gateway.slot { slots[slot] = gateway.name }
        }
        UNUserNotificationCenter.current().setNotificationCategories(
            NotificationCatalog.categories(slots: slots, questionChoices: questionChoices)
        )
    }

    // MARK: - Where the person is

    /// The chats on screen: the one open on each gateway a visible window or scene shows, not only
    /// the last-used gateway's (`VisibleChats`). Only while someone can be reading them
    /// (`BotRoster.isInFront`): a Mac behind other apps or locked keeps its scene active, and the
    /// chat it shows then gets its notification, as it counts on the Dock badge.
    var visibleChats: VisibleChats {
        guard let model else { return .none }
        return VisibleChats(isActive: isActive && BotRoster.isInFront, gateways: model.windows.visibleGateways) { id in
            guard let workspace = model.workspaces[id] else { return [] }
            if case .group(let room)? = workspace.selection { return [room] }
            let conversation = workspace.currentConversation
            return [conversation.sessionID, conversation.stableKey].compactMap { $0 }
        }
    }

    /// The app's gateway a notice is about: a push names its gateway's installation, the Mac's own
    /// notices the gateway itself. Nil when the app doesn't know it.
    private func gatewayID(of notice: PushNotice) -> UUID? {
        guard let id = notice.gateway?.id else { return nil }
        if let gateway = shared.gateway(id) { return gateway.appID }
        return UUID(uuidString: id).flatMap { model?.workspaces[$0] == nil ? nil : $0 }
    }

    /// The chat a notice is about is open in a visible window, on the notice's own gateway.
    func isShowing(_ notice: PushNotice) -> Bool {
        visibleChats.isShowing(notice, on: gatewayID(of: notice))
    }

    #if os(iOS)
    /// Tells each gateway the chat open on it (nil for none), and records what it was told.
    private func reportPresence(_ chats: [UUID: String?], generation: Int) async {
        guard let model, deviceToken != nil, presenceGate.canSendForeground(for: generation) else { return }
        let deviceID = shared.deviceID
        for (id, chat) in chats {
            guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else { return }
            guard let workspace = model.workspaces[id], let roster = workspace.roster, roster.state.isOnline else { continue }
            lastPresence[id] = (chat, .now)
            let answer: AppPushClient.PresenceAnswer?
            do {
                answer = try await AppPushClient { try await roster.request($0, $1) }.setPresence(
                    .foreground, deviceID: deviceID, visibleChat: chat)
            } catch {
                // Presence only keeps the open chat from bannering; it stays quiet (§15.5).
                Self.logQuiet("presence", error)
                answer = nil
            }
            guard presenceGate.canSendForeground(for: generation), !Task.isCancelled else {
                // Backgrounded while the request was in flight: don't overwrite away's cleared state.
                if !presenceGate.isActive { lastPresence[id] = nil }
                return
            }
            if let answer, let installation = installationID(for: workspace.id) {
                shared.recordOpen(answer.open, gateway: installation)
            }
            if let reads = answer?.reads { followReads(reads, in: workspace) }
        }
        reschedulePeriodicWake()
        await applyBadge()
    }

    /// Leaving the app: gateways push again, including for the chat that was on screen, and keep
    /// the chats the person is likely to come back to current while the app is away (`sync`).
    private func reportAway() {
        guard let model, deviceToken != nil else { return }
        lastPresence = [:]
        let deviceID = shared.deviceID
        let countsUnread = shared.badgeMode == .unreadChats
        // Away, the gateways' counts stand alone, less what a plugin before 1.4.8 counted that the app
        // didn't show (a request nobody can answer): that plugin sends no badge pushes meanwhile, which
        // would put it back on the icon (#86).
        let older = Set(model.workspaces.keys.filter { !AppPushClient.countsOnlyAnswerable(pluginVersion: pluginVersions[$0]) }
            .compactMap(installationID(for:)))
        let pinned = shared.leave(olderPlugins: older)
        let targets = model.workspaces.values.compactMap { workspace -> (UUID, BotRoster, [String], AwayBadge?, Int)? in
            guard gatewayStates[workspace.id]?.isOn == true, let roster = workspace.roster else { return nil }
            // What the badge counts, so the plugin keeps it right while the app is away.
            var badge: AwayBadge?
            if countsUnread, !pinned.contains(installationID(for: workspace.id) ?? "") {
                let lists = workspace.unread.badgeLists(
                    onBadge: shared.unread(gateway: workspace.id),
                    retained: unreadBuffer.retainedOffscreen(gateway: workspace.id),
                    reads: shared.reads(gateway: workspace.id),
                    sharedMutes: shared.mutes(gateway: workspace.id)
                )
                badge = (lists.unread, lists.muted, workspace.unread.listedChats(), workspace.unread.unmarkedChats())
            }
            return (workspace.id, roster, workspace.chatsToKeepCurrent(showing: workspace.id == model.currentWorkspace?.id), badge,
                    shared.badge(besides: workspace.id))
        }
        // Background time for it, given back before it runs out even if a gateway is slow to answer.
        let activity = BackgroundActivity()
        activity.begin("Hermes presence")
        // What the icon shows as the app leaves: the plugin sets it right when that isn't its count.
        let shown = shared.badge
        Task {
            for (gateway, roster, chats, badge, others) in targets where roster.state.isOnline {
                let answer: AppPushClient.PresenceAnswer?
                do {
                    answer = try await AppPushClient { try await roster.request($0, $1, timeout: .seconds(5)) }
                        .setPresence(.away, deviceID: deviceID, sync: chats, unread: badge?.unread, muted: badge?.muted,
                                     listed: badge?.listed, unmarked: badge?.unmarked, badgeOthers: badge == nil ? nil : others,
                                     badge: badge == nil ? nil : shown)
                } catch {
                    // The app is leaving, so nothing could show it; the next notice carries the
                    // gateway's count, and presence and read sync stay quiet (§15.5).
                    Self.logQuiet("presence on leaving", error)
                    answer = nil
                }
                // The open requests as they are now: a count kept from a notice hours ago (a request
                // answered elsewhere while the phone slept) leaves the icon here.
                if let answer, let installation = installationID(for: gateway) {
                    if older.contains(installation) {
                        shared.recordLeavingOpen(answer.open, gateway: installation)
                    } else {
                        shared.recordOpen(answer.open, gateway: installation)
                    }
                }
            }
            await applyBadge()
            activity.end()
        }
    }
    #endif

    func installationID(for appID: UUID) -> String? {
        shared.gateways.first { $0.value.appID == appID }?.key
    }

    // MARK: - Badge

    /// Asks each gateway's plugin for its open "needs you" requests and the reads it holds, then sets
    /// the badge: those requests, plus the unread chats in Unread Chats mode (`docs/notifications.md`
    /// §2 Badge).
    func refreshBadge() async {
        guard let model else { return }
        #if os(macOS)
        openAskedAt = .now
        #endif
        badgeTracker.invalidate()
        let deviceID = shared.deviceID
        for workspace in model.workspaces.values where gatewayStates[workspace.id]?.isOn == true {
            guard let roster = workspace.roster, roster.state.isOnline else { continue }
            let status: AppPushClient.Status
            do {
                status = try await AppPushClient(transport: { try await roster.request($0, $1) }).status(deviceID: deviceID)
            } catch {
                // The badge keeps its last count until the next check; badges stay quiet (§15.5).
                Self.logQuiet("badge refresh", error)
                continue
            }
            guard let installation = status.installationID else { continue }
            shared.recordOpen(status.open, gateway: installation)
            if let reads = status.reads { followReads(reads, in: workspace) }
        }
        await applyBadge()
    }

    func applyBadge() async {
        // Lists for gateways the app no longer has would count for ever.
        if let gateways = model?.workspaces.keys {
            let current = Set(gateways)
            if current != lastKeptGateways {
                shared.keepUnread(gateways: current)
                lastKeptGateways = current
            }
        }
        noteShownRequests()
        let badge = shared.badge
        #if os(iOS)
        guard badgeTracker.shouldApply(badge) else { return }
        let generation = badgeTracker.beginApply()
        #if DEBUG
        // The simulator's icon badge can't be read from outside, so checks read it here.
        ConnectionLog.logger.notice("badge: set \(badge, privacy: .public) (\(self.shared.badgeMode.rawValue, privacy: .public))")
        #endif
        do {
            try await UNUserNotificationCenter.current().setBadgeCount(badge)
            badgeTracker.didApply(badge, generation: generation)
        } catch {
            // Allow retry on the next reconciliation; badges stay quiet (§15.5).
            badgeTracker.didFail()
            Self.logQuiet("badge", error)
        }
        #else
        let label = badge > 0 ? "\(badge)" : nil
        guard badgeTracker.shouldApply(badge) || NSApp.dockTile.badgeLabel != label else { return }
        let generation = badgeTracker.beginApply()
        #if DEBUG
        ConnectionLog.logger.notice("badge: set \(badge, privacy: .public) (\(self.shared.badgeMode.rawValue, privacy: .public))")
        #endif
        NSApp.dockTile.badgeLabel = label
        badgeTracker.didApply(badge, generation: generation)
        #endif
    }

    /// In front, and on the Mac whenever it runs, a gateway's open requests count on the badge only as
    /// far as the app shows them waiting (`PushShared.recordShown`, `docs/notifications.md` §2 Badge): a
    /// count the plugin kept for a request nobody can answer held the icon at 1 with nothing to answer (#86).
    private func noteShownRequests() {
        guard let model else { return }
        #if os(iOS)
        // Woken in the background, the app shows nothing: the gateways' counts stand.
        guard isActive else {
            shared.recordShown(nil)
            return
        }
        #endif
        var counts: [UUID: Int] = [:]
        for workspace in model.workspaces.values { counts[workspace.id] = shownRequests(in: workspace) }
        shared.recordShown(counts)
    }

    /// What the app shows waiting on the person in a gateway (`ShownRequests`): the approvals and
    /// questions on its chats' cards and docks, and the chats and group chats whose row waits on them.
    private func shownRequests(in workspace: BotWorkspace) -> Int {
        var cards: [String: [String]] = [:]
        for (key, conversation) in workspace.attachedConversations {
            cards[key, default: []] += conversation.waitingItems.map(\.id)
        }
        var waiting = Set(workspace.activity.lines.filter { $0.value.needsYou }.keys)
        if let rooms = workspace.roster?.groupRooms {
            for room in rooms.rooms where rooms.needsYou(room.id) { waiting.insert("room:" + room.id) }
        }
        return ShownRequests.count(cards: cards, waiting: waiting)
    }

    /// A gateway's mute list changed (`UnreadStore.sharePushMutes`): invalidates `gateway`'s
    /// unread memo so the following snapshot flush reconciles muted/unmuted offscreen notices
    /// without disabling zero-I/O memoization on unchanged recomputations.
    func mutesChanged(gateway: UUID) {
        unreadBuffer.noteMutesChanged(gateway: gateway)
        badgeTracker.invalidate()
    }

    /// A gateway's unread, unmuted chats changed (`UnreadStore`): the badge follows when it
    /// counts them. Unchanged snapshots short-circuit before touching `PushShared` (`UserDefaults`),
    /// and mutations coalesce while active (flushed synchronously before `reportAway`).
    func unreadChanged(_ chats: [UnreadChat], awaiting: [UnreadChat], countable: CountableChats?, gateway: UUID) {
        // Before its list has loaded, a gateway keeps what the badge knew.
        guard let countable else { return }
        let snapshot = UnreadSyncBuffer.Snapshot(chats: chats, awaiting: awaiting, countable: countable)
        guard unreadBuffer.submit(snapshot, gateway: gateway) else { return }
        markDirty(.unread)
    }

    // MARK: - Notices

    /// Removes every delivered notice about these requests (answered here, or anywhere).
    func removeDelivered(requests ids: Set<String>) async {
        guard !ids.isEmpty else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let gone = delivered.filter { notification in
            let info = notification.request.content.userInfo
            return (info[PushUserInfo.request] as? String).map(ids.contains) ?? ids.contains(notification.request.identifier)
        }.map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: gone + Array(ids))
    }

    /// Chats changed while the app was away (`sync`, a background push): they're read now and kept
    /// on the device, so they show as they are when the person comes back (`docs/notifications.md` §2).
    func sync(_ notice: PushNotice) async {
        // Woken from scratch, the app may still be setting up.
        for _ in 0..<20 where model == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        // Reads elsewhere first: the chats it reads now are counted again, and must not count those.
        await followReads(in: notice)
        guard let model, let appID = shared.gateway(notice.gateway?.id)?.appID,
              let workspace = model.workspaces[appID], !notice.sessions.isEmpty else { return }
        let began = Date.now
        ConnectionLog.logger.notice("push: keeping \(notice.sessions.count, privacy: .public) chats current")
        await workspace.keepCurrent(chats: notice.sessions, within: .seconds(20))
        ConnectionLog.logger.notice("push: chats read in \(Int(Date.now.timeIntervalSince(began) * 1000), privacy: .public)ms")
    }

    /// A withdrawal (background push): the request was answered, timed out or was cancelled.
    func withdraw(_ notice: PushNotice) async {
        badgeTracker.invalidate()
        let ids = Set(notice.ids)
        await removeDelivered(requests: ids)
        await followReads(in: notice)
        await applyBadge()
        #if os(iOS)
        (activities as? TurnActivityController)?.requestsResolved(ids)
        #endif
    }

    /// Foreground rule: no banner for the chat on screen (its card docks), banners for the rest. A
    /// request the chat on screen is waiting on still goes quietly into Notification Center, so it's
    /// on the Lock Screen if the person walks away without answering (answering withdraws it).
    func presentation(for notice: PushNotice?) -> UNNotificationPresentationOptions {
        guard let notice else { return [.banner, .list, .sound] }
        if notice.kind == .withdraw || notice.kind == .sync || notice.kind == .read { return [] }
        // The Notification Service Extension runs `noteUnread` / `noteRead` before `willPresent`.
        // Reconcile only the visible chat on screen (leaving unrelated offscreen chats untouched),
        // or invalidate the gateway memo for offscreen notices so storage stays coherent.
        let affectedGateway = gatewayID(of: notice)
        badgeTracker.invalidate()
        // The window showing it is on the notice's own gateway: that's where the reply is fetched.
        if let id = visibleChats.gateway(showing: notice, on: affectedGateway) {
            if unreadBuffer.reconcileVisibleNotice(notice, gateway: id) {
                markDirty(.unread, immediate: true)
            }
            if let workspace = model?.workspaces[id] { catchUp(notice, in: workspace) }
            return notice.kind.needsYou ? [.list] : []
        }
        if let affectedGateway {
            unreadBuffer.noteOffscreenNotice(notice, gateway: affectedGateway)
        } else {
            unreadBuffer.invalidateAll()
        }
        return notice.kind == .task || notice.kind == .background || notice.kind == .tidied ? [.list] : [.banner, .list, .sound]
    }

    func handle(_ response: PushResponder.Response) async {
        guard model != nil else {
            pendingResponses.append(response)
            return
        }
        await PushResponder.handle(response, center: self)
    }

    // MARK: - Opening

    /// Shows the chat (or room, or Tasks) a notice is about, on the gateway it's from. A notice
    /// from a gateway the app can't tell opens nothing, rather than a chat on another gateway.
    func open(_ notice: PushNotice) {
        guard let model else { return }
        guard let appID = openingGateway(of: notice), let workspace = model.workspaces[appID] else {
            // A newer tap still wins over an older one waiting for its lists.
            cancelRoute()
            return
        }
        model.select(appID)
        show(notice, in: workspace)
    }

    /// The gateway a tap opens a notice in (`NoticeGateway`): the relay's installation id, or the
    /// app's own id on the Mac's notifications.
    func openingGateway(of notice: PushNotice) -> UUID? {
        guard let model else { return nil }
        return NoticeGateway.resolve(
            notice.gateway?.id,
            installations: shared.gateways.mapValues(\.appID),
            workspaces: Set(model.workspaces.keys),
            selected: model.selectedBotID
        )
    }

    /// Opens what a notice names in its gateway (`NoticeRouting.step`), for a push here and for
    /// the Mac's own notifications. A chat the app knows opens at once. A tap that comes before
    /// the gateway's lists (the app launching, or reconnecting as it comes back) waits for them,
    /// longer while the gateway is still connecting, so it opens the right Bot or room late
    /// rather than the chat list with an error. The device's copies can miss a Bot or a chat made
    /// since, so it's the gateway's lists that are waited for. Only the newest tap or link opens.
    func show(_ notice: PushNotice, in workspace: BotWorkspace) {
        let generation = beginRoute(in: workspace)
        if case .go(let destination) = nextStep(for: notice, in: workspace, waited: false) {
            return go(to: destination, notice, in: workspace)
        }
        let started = ContinuousClock.now
        pendingRoute = Task { [weak self] in
            while let self, self.isCurrentRoute(generation) {
                let waited = !self.readiness(in: workspace).keepsWaiting(after: .now - started)
                switch self.nextStep(for: notice, in: workspace, waited: waited) {
                case .go(let destination):
                    return self.go(to: destination, notice, in: workspace)
                case .wait:
                    try? await Task.sleep(for: .milliseconds(250))
                case .lookUp(let chat, let bot):
                    let found = await Self.holds(chat, client: workspace.client)
                    guard self.isCurrentRoute(generation) else { return }
                    if found == nil, NoticeReadiness.asksAgain(after: .now - started) {
                        // Not reachable yet (a reconnect, or a dead socket that still reads
                        // online after a wake): asked again for as long as a reconnect is waited for.
                        try? await Task.sleep(for: .seconds(1))
                        continue
                    }
                    return self.go(to: NoticeRouting.lookedUp(chat, bot: bot, found: found), notice, in: workspace)
                }
            }
        }
    }

    /// Opens the chat a Live Activity's tap names (`ChatLink`, `docs/notifications.md` §4), once
    /// the Bots and the chat list are in, as for a notice. Only a chat the app knows opens; any
    /// other lands on the chat list. It only shows the chat: nothing is sent, answered or fetched
    /// for it, and no draft changes.
    func show(_ link: ChatLink, in workspace: BotWorkspace) {
        let generation = beginRoute(in: workspace)
        guard !routing(in: workspace).decidesNow(link.session, readiness: readiness(in: workspace)) else {
            return open(link, in: workspace)
        }
        let started = ContinuousClock.now
        pendingRoute = Task { [weak self] in
            while let self, self.isCurrentRoute(generation) {
                let readiness = self.readiness(in: workspace)
                if self.routing(in: workspace).decidesNow(link.session, readiness: readiness)
                    || !readiness.keepsWaiting(after: .now - started) {
                    return self.open(link, in: workspace)
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    /// A newer tap or link replaces the one still waiting (`docs/notifications.md` §3): its
    /// generation is the one a waiting route checks before it opens anything. It holds back its
    /// gateway's window restore until it ends (`endRoute`).
    private func beginRoute(in workspace: BotWorkspace) -> Int {
        cancelRoute(replacedIn: workspace)
        workspace.outsideRouteBegan()
        routeWorkspace = workspace
        return routeGeneration
    }

    /// Drops the route still waiting. Its gateway's window is no longer held for it, unless the
    /// newer tap holds that same gateway.
    private func cancelRoute(replacedIn next: BotWorkspace? = nil) {
        if let routeWorkspace, routeWorkspace !== next { routeWorkspace.outsideRouteEnded(opened: false) }
        routeWorkspace = nil
        pendingRoute?.cancel()
        pendingRoute = nil
        routeGeneration += 1
    }

    /// The route decided: what it opened holds the window against its restore; nothing opened
    /// lets the window come back where it was.
    private func endRoute(in workspace: BotWorkspace, opened: Bool) {
        if routeWorkspace === workspace { routeWorkspace = nil }
        workspace.outsideRouteEnded(opened: opened)
    }

    private func isCurrentRoute(_ generation: Int) -> Bool {
        generation == routeGeneration && !Task.isCancelled
    }

    private func nextStep(for notice: PushNotice, in workspace: BotWorkspace, waited: Bool) -> NoticeStep {
        let bots = Set(shared.botNames(gateway: workspace.id).keys).union(workspace.roster?.profiles.map(\.name) ?? [])
        return routing(in: workspace).step(for: notice, readiness: readiness(in: workspace), bots: bots, waited: waited)
    }

    /// How far this gateway's lists are in, for a tap that came before them.
    func readiness(in workspace: BotWorkspace) -> NoticeReadiness {
        let roster = workspace.roster
        let gateway: NoticeConnection = switch workspace.connection {
        case .idle: .idle
        case .connecting: .connecting
        case .online: .online(listed: true)
        case .failed(let error): .failed(retrying: error.keepsChecking && workspace.keepsConnected)
        }
        let botMode: NoticeConnection? = switch roster?.state {
        case nil: nil
        case .idle?: .idle
        case .connecting?: .connecting
        case .online?: .online(listed: roster?.hasLiveList == true)
        case .signInRequired?, .failed?: .failed(retrying: false)
        }
        let failure: HermesError? = if case .failed(let error) = workspace.connection { error } else { nil }
        let unavailable = NoticeReadiness.isUnavailable(failure: failure, hasClient: workspace.client != nil)
        return NoticeReadiness(
            chatsListed: workspace.hasFetchedSessions,
            botsListed: roster?.hasLiveList ?? true,
            roomsListed: roster.map { $0.groupRooms.hasListed } ?? true,
            connecting: NoticeReadiness.isConnecting(gateway: gateway, botMode: botMode, gatewayUnavailable: unavailable),
            gatewayUnavailable: unavailable,
            botChatsRead: roster.map { !$0.isReadingOtherChats } ?? true
        )
    }

    /// Whether the gateway holds a chat (`GET /api/sessions/{id}`): nil when it couldn't say.
    private static func holds(_ chat: String, client: HermesClient?) async -> Bool? {
        guard let client else { return nil }
        do {
            _ = try await client.session(id: chat)
            return true
        } catch HermesError.notFound {
            return false
        } catch {
            return nil
        }
    }

    private func open(_ link: ChatLink, in workspace: BotWorkspace) {
        switch routing(in: workspace).knownChat(link.session) {
        case .bot(let profile)?:
            workspace.sidebarMode = .bots
            workspace.selection = .bot(profile)
        case .botChat(let profile, let chat)?:
            workspace.sidebarMode = .bots
            workspace.selection = .botChat(profile, chat)
        case .chat(let key)?:
            workspace.sidebarMode = .chats
            workspace.selection = .session(key)
        default:
            return endRoute(in: workspace, opened: showUnknownLink(in: workspace))
        }
        endRoute(in: workspace, opened: true)
    }

    /// A link to a chat the app doesn't know (`NoticeRouting.unknownLink`): the chat list on a
    /// gateway that lists chats; where the person is when Bot Mode is what works, or they're on Bots.
    /// True when it showed the chat list.
    @discardableResult
    func showUnknownLink(in workspace: BotWorkspace) -> Bool {
        let onBots = switch workspace.selection {
        case .bot?, .botChat?, .group?: true
        default: workspace.sidebarMode == .bots
        }
        let decision = NoticeRouting.unknownLink(
            botMode: workspace.roster != nil, gatewayUnavailable: readiness(in: workspace).gatewayUnavailable, onBots: onBots)
        if decision == .chatList { workspace.showChatList() }
        return decision == .chatList
    }

    private func go(to destination: NoticeDestination?, _ notice: PushNotice, in workspace: BotWorkspace) {
        // A notice that names nothing to open (no chat and no Bot) leaves the window where it was.
        defer { endRoute(in: workspace, opened: destination != nil) }
        switch destination {
        case .card(let card, let board, let projectID)?:
            workspace.openCard(card, board: board, projectID: projectID)
        case .tidying(let bot)?:
            workspace.openLearned(.tidying, bot: bot)
        case .room(let room)?:
            workspace.sidebarMode = .bots
            workspace.selection = .group(room)
        case .tasks?:
            workspace.selection = .tasks
        case .bot(let profile)?:
            workspace.sidebarMode = .bots
            workspace.selection = .bot(profile)
            catchUp(notice, in: workspace)
        case .botChat(let profile, let chat)?:
            workspace.sidebarMode = .bots
            workspace.selection = .botChat(profile, chat)
            catchUp(notice, in: workspace)
        case .chat(let key)?:
            workspace.sidebarMode = .chats
            workspace.selection = .session(key)
            catchUp(notice, in: workspace)
        case nil:
            break
        }
    }

    /// What the app knows of this gateway's Bots and chats right now. What was shared with the
    /// extension fills in for a roster that hasn't loaded.
    func routing(in workspace: BotWorkspace) -> NoticeRouting {
        var chatKeys: [String: String] = [:]
        for session in workspace.sessions {
            chatKeys[session.stableID] = session.stableID
            chatKeys[session.id] = session.stableID
        }
        return NoticeRouting(
            botChats: shared.botChats(gateway: workspace.id).merging(workspace.roster?.botChats ?? [:]) { $1 },
            chatKeys: chatKeys,
            botOtherChats: shared.botOtherChats(gateway: workspace.id).merging(workspace.roster?.botOtherChats ?? [:]) { $1 }
        )
    }

    /// What a reply or a message announced is fetched at once in the chat it opened, or the one on
    /// screen it arrived for (`ConversationModel.notificationOpened`): on a busy Mac, waiting for
    /// the roster to notice took most of a minute.
    func catchUp(_ notice: PushNotice, in workspace: BotWorkspace) {
        guard [.reply, .message, .background].contains(notice.kind) else { return }
        switch workspace.selection {
        case .bot?, .botChat?, .session?: workspace.currentConversation.notificationOpened(sentAt: notice.sentAt)
        default: break
        }
    }

    /// Shares each Bot's display name by profile with the service extension synchronously whenever
    /// it changes, independent of the 600 s face-render window (`NotificationService.swift`).
    private func shareBotNames(of workspace: BotWorkspace) {
        guard let roster = workspace.roster, !roster.profiles.isEmpty else { return }
        let names = Dictionary(roster.profiles.map { ($0.name, $0.title) }, uniquingKeysWith: { first, _ in first })
        guard names != sharedBotNames[workspace.id] else { return }
        sharedBotNames[workspace.id] = names
        shared.setBotNames(names, gateway: workspace.id)
    }

    /// Shares each Bot's own chats and other chats with the service extension when they change,
    /// so their notices say who they're from and open the Bot (`PushNotice.nameBot`), and a tap
    /// before Bot Mode connects opens them on Bots.
    private func shareBotChats(of workspace: BotWorkspace) {
        guard let roster = workspace.roster, !roster.profiles.isEmpty else { return }
        let chats = roster.botChats
        if chats != sharedBotChats[workspace.id] {
            sharedBotChats[workspace.id] = chats
            shared.setBotChats(chats, gateway: workspace.id)
        }
        let others = roster.botOtherChats
        if others != sharedBotOtherChats[workspace.id] {
            sharedBotOtherChats[workspace.id] = others
            shared.setBotOtherChats(others, gateway: workspace.id)
        }
    }

    // MARK: - Chats

    /// A chat's title as the sidebar shows it.
    func chatTitle(of conversation: ConversationModel, in workspace: BotWorkspace) -> String {
        if conversation.isBotChat { return conversation.askerName }
        if let key = conversation.stableKey, let title = workspace.session(forKey: key)?.title, !title.isEmpty {
            return title
        }
        return String(localized: "New Chat")
    }

    func recordActivityError(_ refusal: Problem.ActivityRefusal, _ error: any Error) {
        let failure = error as NSError
        activityError = (Problem.liveActivityFailed(refusal), Problem.Detail(domain: failure.domain, code: failure.code))
    }

    // MARK: - Faces

    #if os(iOS)
    private func syncWidgetDirectoryIfChanged(from model: AppModel) {
        let sources = model.botShortcutSources
        let digest = widgetDirectoryDigest(from: model, sources: sources)
        guard syncCoalescer.needsSync(digest: digest, for: "widgetDirectory") else { return }
        syncWidgetDirectory(from: model, sources: sources)
        syncCoalescer.recordSynced(digest: digest, for: "widgetDirectory")
    }

    private func widgetDirectoryDigest(from model: AppModel, sources: [BotMessageShortcut.Source]) -> Int {
        var hasher = Hasher()
        hasher.combine(model.selectedBotID)
        for bot in model.bots { hasher.combine(bot.id) }
        for source in sources {
            hasher.combine(source.gatewayID)
            hasher.combine(source.gatewayName)
            guard let roster = model.workspaces[source.gatewayID]?.roster else { continue }
            for item in source.bots {
                guard let profile = roster.visibleBots.first(where: { $0.name == item.profile }) else { continue }
                hasher.combine(item.profile)
                hasher.combine(item.title)
                let faceMood = roster.faceMood(for: item.profile)
                let mood: BotWidget.Mood = faceMood == .sleeping ? .sleeping : faceMood == .idle ? .idle : .working
                hasher.combine(mood)
                let appearance = roster.appearance(for: profile)
                hasher.combine(appearance.look)
                hasher.combine(appearance.imageURL != nil)
            }
        }
        return hasher.finalize()
    }

    private func syncWidgetDirectory(from model: AppModel, sources: [BotMessageShortcut.Source]) {
        let store = BotWidgetDirectoryStore(defaults: shared.defaults)
        let old = cachedWidgetDirectory ?? store.read()
        var directory = old
        directory.lastGateway = model.selectedBotID
        let loaded = Set(sources.map(\.gatewayID))
        let oldByTarget = Dictionary(old.bots.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        var bots: [BotWidget] = []
        for source in sources {
            directory.gatewayNames[source.gatewayID] = source.gatewayName
            guard let roster = model.workspaces[source.gatewayID]?.roster else { continue }
            for item in source.bots {
                guard let target = BotWidget.Target(gatewayID: source.gatewayID, profile: item.profile),
                      let profile = roster.visibleBots.first(where: { $0.name == item.profile }) else { continue }
                let oldBot = oldByTarget[target]
                let faceMood = roster.faceMood(for: item.profile)
                let mood: BotWidget.Mood = faceMood == .sleeping ? .sleeping : faceMood == .idle ? .idle : .working
                let appearance = roster.appearance(for: profile)
                var bot = BotWidget(target: target, name: item.title, look: appearance.look,
                                    mood: mood, moodAt: oldBot?.mood == mood ? oldBot!.moodAt : .now)
                bot.isPhoto = appearance.imageURL != nil
                bots.append(bot)
            }
        }
        bots += old.bots.filter { !loaded.contains($0.target.gatewayID) && model.workspaces[$0.target.gatewayID] != nil }
        let order = model.bots.filter { $0.id == model.selectedBotID } + model.bots.filter { $0.id != model.selectedBotID }
        let ranks = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($0.element.id, $0.offset) })
        bots = bots.enumerated().sorted {
            let a = ranks[$0.element.target.gatewayID] ?? .max
            let b = ranks[$1.element.target.gatewayID] ?? .max
            return a == b ? $0.offset < $1.offset : a < b
        }.map(\.element)
        directory.bots = bots
        let newByTarget = Dictionary(bots.map { ($0.target, $0) }, uniquingKeysWith: { first, _ in first })
        var retired = (old.retiredBots ?? []).filter { newByTarget[$0.target] == nil }
        for bot in old.bots where loaded.contains(bot.target.gatewayID) && newByTarget[bot.target] == nil {
            BotWidgetReplyStore(defaults: shared.defaults).clear(target: bot.target, at: .now)
            retired.removeAll { $0.target == bot.target }
            retired.append(.init(target: bot.target, name: bot.name, look: bot.look, isPhoto: bot.isPhoto))
        }
        directory.retiredBots = retired
        cachedWidgetDirectory = directory
        let changed = Set(oldByTarget.keys).union(newByTarget.keys).filter { oldByTarget[$0] != newByTarget[$0] }
        let oldDefault = old.defaultBot(lastGateway: old.lastGateway)?.target
        let newDefault = directory.defaultBot(lastGateway: directory.lastGateway)?.target
        guard old.bots != directory.bots || old.gatewayNames != directory.gatewayNames || old.lastGateway != directory.lastGateway else { return }
        store.write(directory)
        reloadBotWidgets(changed: Set(changed), oldDefault: oldDefault, newDefault: newDefault)
    }

    private func reloadBotWidgets(changed: Set<BotWidget.Target>, oldDefault: BotWidget.Target?, newDefault: BotWidget.Target?) {
        Task {
            await BotWidgetReload.matching(changed, oldDefault: oldDefault, newDefault: newDefault)
        }
    }

    nonisolated private struct FaceRenderJob: Sendable {
        let key: String
        let url: URL
        let look: FaceLook
        let photo: CGImage?
        let expectedPhoto: Bool
    }

    /// Saves each Bot's face off `@MainActor` via `FacePainter` `CGContext` where the extensions
    /// find it: communication notifications and the share sheet.
    @concurrent
    private nonisolated static func writeFaces(_ jobs: [FaceRenderJob], restyle: Bool, fallbackKeys: Set<String>) async -> Set<String> {
        var nextFallbacks = fallbackKeys
        let fm = FileManager.default
        for job in jobs {
            let wasFallback = fallbackKeys.contains(job.key)
            // A photo that was evicted from FaceImageCache shouldn't overwrite a valid file on disk
            // with a drawn fallback, and a drawn fallback shouldn't be treated as fresh for 24 h.
            if job.expectedPhoto, job.photo == nil {
                if fm.fileExists(atPath: job.url.path) {
                    nextFallbacks.insert(job.key)
                    continue
                }
            }
            if !restyle, !wasFallback,
               let fresh = try? job.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               Date.now.timeIntervalSince(fresh) < 86_400 {
                continue
            }
            let data: Data?
            if let photo = job.photo {
                data = FacePainter.renderPhotoAvatarPNG(photo, size: 36, scale: 3)
                nextFallbacks.remove(job.key)
            } else {
                data = FacePainter.renderAvatarPNG(job.look, size: 36, scale: 3)
                if job.expectedPhoto {
                    nextFallbacks.insert(job.key)
                } else {
                    nextFallbacks.remove(job.key)
                }
            }
            guard let data else { continue }
            do {
                try fm.createDirectory(at: job.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: job.url, options: .atomic)
            } catch {
                // Without the file the notice shows the system's initials; drawn again next time.
                await MainActor.run { PushCenter.logQuiet("a Bot's notification face", error) }
            }
        }
        return nextFallbacks
    }
    #endif

    /// Saves each Bot's face where the extensions find it: communication notifications and the share sheet.
    func renderFaces(for workspace: BotWorkspace) {
        #if os(iOS)
        guard let roster = workspace.roster, !roster.profiles.isEmpty else { return }
        facesRenderedAt[workspace.id] = .now
        shareBotNames(of: workspace)
        // Faces drawn before the current style (`docs/bot-faces.md`) are drawn again once.
        let styleKey = "faces.style", style = 3
        let restyle = shared.defaults.integer(forKey: styleKey) != style
        let gatewayID = workspace.id
        let jobs: [FaceRenderJob] = roster.profiles.compactMap { bot in
            guard let url = shared.faceURL(gateway: gatewayID, bot: bot.name) else { return nil }
            let appearance = roster.appearance(for: bot)
            let photo = appearance.imageURL.flatMap(FaceImageCache.image(for:))?.cgImage
            return FaceRenderJob(
                key: "\(gatewayID.uuidString):\(bot.name)",
                url: url,
                look: appearance.look,
                photo: photo,
                expectedPhoto: appearance.imageURL != nil
            )
        }
        let jobKeys = Set(jobs.map(\.key))
        let currentFallbacks = facePhotoFallbacks.intersection(jobKeys)
        Task { [weak self] in
            let updatedFallbacks = await Self.writeFaces(jobs, restyle: restyle, fallbackKeys: currentFallbacks)
            guard let self else { return }
            let before = self.facePhotoFallbacks
            self.facePhotoFallbacks.subtract(jobKeys)
            self.facePhotoFallbacks.formUnion(updatedFallbacks)
            if restyle { self.shared.defaults.set(style, forKey: styleKey) }
            if self.facePhotoFallbacks != before { self.reschedulePeriodicWake() }
        }
        #endif
    }
}
