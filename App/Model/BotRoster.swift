import Foundation
import HermesKit
import Network
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Bot Mode for one gateway: the roster of Bots on its Hermes backend (`hermes serve`),
/// their Bot Chats, looks and routines — Hermes Desktop's Bots pane, natively.
///
/// One gateway socket (`/api/ws`) serves every Bot; requests pick the Bot with `profile`.
@MainActor
@Observable
final class BotRoster {
    enum State: Equatable {
        case idle
        case connecting
        case online(version: String?)
        /// The backend needs a (fresh) token or password sign-in.
        case signInRequired(Problem)
        case failed(Problem)

        var isOnline: Bool {
            if case .online = self { true } else { false }
        }

        var isFailed: Bool {
            if case .failed = self { true } else { false }
        }

        /// Why Bot Mode isn't running, as the person reads it (`docs/errors.md` §7.2).
        var problem: Problem? {
            switch self {
            case .signInRequired(let problem), .failed(let problem): problem
            default: nil
            }
        }

        /// What the log says: the problem's id only, never words with an address in them.
        var logLine: String {
            switch self {
            case .idle: "idle"
            case .connecting: "connecting"
            case .online: "online"
            case .signInRequired(let problem): "sign-in required (\(problem.id))"
            case .failed(let problem): "failed (\(problem.id))"
            }
        }
    }

    private(set) var link: BackendLink
    /// Why Bot Mode stopped trying, when it did: the backend refused its sign-in, or the address
    /// is the gateway's rather than the backend's (`docs/setup.md` §4.1). No retry, poll or network change sends
    /// anything until the person signs in, changes the address or asks again (`reconnectNow`).
    private(set) var stop: BotModeStop?
    /// The stop on its way to the client. Trying again waits for it, or it could land after the
    /// client was let through and hold everything back again.
    @ObservationIgnored private var refusing: Task<Void, Never>?

    /// This gateway's backend and this device, for the words of Bot Mode's problems.
    var problemContext: Problem.Context {
        var context = Problem.Context(link.url, place: .backend, name: workspace?.bot.name, device: .current)
        context.signIn = link.signIn
        context.vpnUp = route?.vpnUp ?? TailscaleInterface.isUp()
        return context
    }

    /// Drives an error view for Bot Mode: Check Again walks the ladder against the backend, and a
    /// ladder that finds nothing wrong connects again (a stop included: the person asked).
    /// `wording` puts what the ladder finds in the words of the place showing it. `checksSignIn`
    /// has the ladder ask for an Automatic sign-in too.
    func problemPresenter(
        for problem: Problem, checksSignIn: Bool = false, wording: @escaping (Problem) -> Problem = { $0 },
        onAction: @escaping (Problem.Action) -> Void
    ) -> ProblemPresenter {
        ProblemPresenter(
            problem: problem, url: link.url, context: problemContext,
            environment: checkEnvironment(signsIn: checksSignIn || link.signIn != .automatic), wording: wording, onAction: onAction,
            onRecovered: { [weak self] in Task { await self?.reconnectNow() } })
    }
    private(set) var state: State = .idle {
        didSet {
            guard state != oldValue else { return }
            syncConnected()
            ConnectionLog.logger.notice("bots: \(self.state.logLine, privacy: .public)")
            if state.isOnline { resumeConnectedWaiters() }
        }
    }
    /// Connected, or paused and coming back with the app (`isPaused`). Projected so version-only
    /// updates to `state` (`.online(version: nil)` → `.online(version: "...")`) never invalidate
    /// Bot rows or tiles.
    private(set) var isConnected = false
    /// Whether `state.isOnline` is true, projected so version-only updates don't redraw lists.
    private(set) var isOnline = false

    private func syncConnected() {
        let online = state.isOnline
        if online != isOnline { isOnline = online }
        let connected = (socket != nil || isPaused) && online
        if connected != isConnected { isConnected = connected }
    }
    /// A roster read that failed after the list loaded: the list stays, with a quiet line above
    /// it (`docs/errors.md` §7.2 `bot.refreshSilent`). Cleared by the next read that answers.
    private(set) var refreshProblem: Problem?

    /// Why Bots already listed may be old: Bot Mode stopped after they loaded, or a later read
    /// failed (`docs/errors.md` §7.2 `bot.loadedHidden`, `bot.refreshSilent`).
    var staleProblem: Problem? {
        guard hasLoaded else { return nil }
        return state.problem ?? refreshProblem
    }

    /// Every Bot as `profiles.list` reports it.
    private(set) var profiles: [BotProfile] = []
    /// Pinned first, then most recently active or created. Rebuilt only when the roster changes.
    private(set) var visibleBots: [BotProfile] = []
    private(set) var hiddenBots: [BotProfile] = [] {
        // Hidden or shown again: a hidden Bot's news leaves the badge, a shown one's comes back.
        didSet { if hiddenBots.map(\.name) != oldValue.map(\.name) { workspace?.unread.update() } }
    }
    /// The sections Desktop put the shown Bots in, in `profiles.list` order
    /// (`docs/bots-groups-skills.md` §1.2a). Hidden Bots stay under "Hidden · N".
    var sections: RosterSections {
        RosterSections(listing: profiles.filter { !$0.meta.isHidden }.map(\.meta))
    }
    /// The sections folded on this device, remembered per gateway.
    private(set) var folds = RosterFolds() {
        didSet { UserDefaults.standard.set(Array(folds.folded).sorted(), forKey: Self.foldsKey(botID)) }
    }

    func toggleFold(_ section: RosterSection) {
        folds.toggle(section)
    }

    func setFolded(_ section: RosterSection, _ fold: Bool) {
        folds.setFolded(section, fold)
    }
    /// Where the list came from (`RosterLoad`): the device's copy at a launch, then the gateway's.
    private(set) var load = RosterLoad()
    /// There are Bots to show, from the gateway or, while it loads, from the device's copy.
    var hasLoaded: Bool { load.hasList }
    /// The gateway has answered a roster read: only now can a Bot missing from the list be called
    /// missing (`docs/connecting-and-voice.md` §8).
    var hasLiveList: Bool { load.hasLiveList }
    /// Bots with activity the person hasn't seen (keyed by profile name).
    private(set) var unread: Set<String> = [] {
        didSet {
            guard unread != oldValue else { return }
            workspace?.unread.update()
            botSlots.update(\.unread, for: unread.symmetricDifference(oldValue)) { self.unread.contains($0) }
        }
    }
    /// Bots marked unread by hand (here or on another device): a dot, not a count, until opened.
    private(set) var markedUnread: Set<String> = [] {
        didSet { if markedUnread != oldValue { workspace?.unread.update() } }
    }
    /// Wrote in the last 90 s, or a worker beat in the last 150 s (refreshed every poll).
    private(set) var activeNames: Set<String> = [] {
        didSet { botSlots.update(\.active, for: activeNames.symmetricDifference(oldValue)) { self.activeNames.contains($0) } }
    }
    /// A background worker of theirs beat in the last 150 s.
    private(set) var workingNames: Set<String> = [] {
        didSet { botSlots.update(\.working, for: workingNames.symmetricDifference(oldValue)) { self.workingNames.contains($0) } }
    }
    /// Bots answering another Bot where no events reach the app (`ElsewhereTurn`, `docs/chat.md`
    /// a turn going on elsewhere): Hermes runs that turn in a one-shot `hermes -p <bot> chat`, which
    /// `session.active_list` doesn't list. Read from the Bot Chat's last rows when it moves.
    private(set) var runningElsewhere: [String: ElsewhereTurn] = [:] {
        didSet {
            guard runningElsewhere != oldValue else { return }
            workspace?.activity.elsewhereChanged()
            botSlots.update(\.elsewhere, for: Set(runningElsewhere.keys).union(oldValue.keys)) { self.runningElsewhere[$0] }
        }
    }
    /// Each Bot Chat as last read for `runningElsewhere` (id, count, last activity).
    @ObservationIgnored private var elsewhereTips: [String: String] = [:]
    @ObservationIgnored private var elsewhereReads: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var elsewhereRecheck: Task<Void, Never>?
    /// Where the roster lost track of a Bot Chat's last turn (`BotTurnBook`, in memory). Where one
    /// settled is the chat's own record on the device (`KeptTurn.stoppedAt`), which the roster reads
    /// for every Bot and writes when it settles a turn no chat followed (`recoverOwnTurn`). The row,
    /// its tile, its face and every working line follow both (`docs/bots-groups-skills.md` §1.2).
    @ObservationIgnored private var turnBook = BotTurnBook()
    @ObservationIgnored private let keptTurns = KeptTurns()
    @ObservationIgnored private var ownTurnRecoveries: [String: Task<Void, Never>] = [:]
    /// Bots shown working for their own turn stopping mid-work (`recoverOwnTurn`): each roster read
    /// looks at them again, so a turn that died while the socket was down settles as soon as it's back,
    /// not at the next 30 s re-read.
    @ObservationIgnored private var ownTurns: Set<String> = []
    /// Photo avatars, as `FaceImageCache` keys, by profile name.
    private(set) var photos: [String: String] = [:] {
        didSet {
            guard photos != oldValue else { return }
            shownPhotos = photos
            refreshMemberFaces()
            botSlots.update(\.photo, for: Set(photos.keys).union(oldValue.keys)) { self.photos[$0] }
        }
    }
    /// The Bot Chat on screen, which never counts as unread.
    /// The Bot Chat on screen. Opening it isn't reading it: the chat marks it read once its newest
    /// message has been on screen (`TranscriptView`, `docs/inbox.md` §4).
    var openBot: String?
    /// Another chat of a Bot's on screen (its key, `BotChats.key`): read as it's shown.
    var openChatKey: String? {
        didSet {
            if let openChatKey { markChatRead(openChatKey) }
            guard openChatKey != oldValue else { return }
            let bots = [oldValue, openChatKey].compactMap { $0.flatMap(BotChats.parse(key:))?.bot }
            botSlots.update(\.openChatKey, for: bots) { BotChats.openKey(self.openChatKey, of: $0) }
        }
    }

    /// Each Bot's other chats, newest first (`docs/bots-groups-skills.md` §1.2b).
    private(set) var otherChats: [String: [BotOtherChat]] = [:] {
        didSet { botSlots.update(\.otherChats, for: Set(otherChats.keys).union(oldValue.keys)) { self.otherChats[$0] ?? [] } }
    }
    /// Whether this Hermes lists a Bot's chats: an older one has no `/api/profiles/sessions`.
    private(set) var chatsSupport: BotChatsSupport = .unknown
    /// The other chats opened this launch, by key; a new chat is under its `new` key until Hermes
    /// makes it.
    @ObservationIgnored private var chatConversations: [String: ConversationModel] = [:] {
        didSet { receiversStale = true }
    }
    /// The other chats' keys, least recently opened first: past a dozen the oldest go
    /// (`docs/chat.md` §3c.5).
    @ObservationIgnored private var chatRecent: [String] = []
    /// In-flight session releases for evicted other chats, by chat key, so a delete waits for
    /// release and a rapid reopen never races an older close.
    @ObservationIgnored private var evictingReleases: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    /// What each Bot's sessions looked like when its chats were last read, so only a Bot whose
    /// sessions moved is read again.
    @ObservationIgnored private var chatTips: [String: String] = [:]
    @ObservationIgnored private var chatReads: [String: Task<Void, Never>] = [:]
    /// When each other chat was last read on this device: a chat that moved since is unread.
    private var chatReadMarks: [String: Date] = [:] {
        didSet {
            // Only the Bots whose marks moved hear about it.
            let bots = BotChats.bots(movedBetween: oldValue, and: chatReadMarks)
            guard !bots.isEmpty else { return }
            botSlots.update(\.readMarks, for: bots) { self.readMarks(of: $0) }
        }
    }
    /// Which Bots show their chats in the Bots list on this device.
    var chatFolds = BotChatFolds() {
        didSet { UserDefaults.standard.set(Array(chatFolds.open).sorted(), forKey: "botChats.open.\(botID.uuidString)") }
    }

    /// Sheets, shared by the sidebar and the chat toolbar.
    var editingBot: String?
    var routinesBot: String?
    /// Another chat being renamed or asked about before it's deleted (`BotChatPrompts`).
    var renamingChat: BotChatRef?
    var deletingChat: BotChatRef?
    /// The routine Routines opens on (a delivery's name tapped in a chat), by its title.
    var routinesFocus: String?
    var isCreatingBot = false

    @ObservationIgnored let botID: UUID
    @ObservationIgnored private let store: BotStore
    @ObservationIgnored private var client: BackendClient
    /// The backend's REST client, for the audio routes (`docs/voice.md` §10).
    var backendClient: BackendClient { client }
    @ObservationIgnored private var socket: GatewaySocket? {
        didSet { syncConnected() }
    }
    @ObservationIgnored private var pumpTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var conversations: [String: ConversationModel] = [:] {
        didSet { receiversStale = true }
    }
    /// Normal chats running over this socket (every chat does while it's connected), held
    /// weakly by the workspace that owns them; routed like Bot Chats.
    @ObservationIgnored private var gatewayChats: [ObjectIdentifier: WeakConversation] = [:] {
        didSet { receiversStale = true }
    }
    /// Every chat this socket serves, by its `runtimeSessionID`, in `allConversations` order:
    /// a socket frame finds its chat without walking them all. Built again on the next frame
    /// after a chat comes or goes (`receiversStale`) or any chat's runtime id moves
    /// (`ConversationModel.runtimeSessionMoves`), so it never answers from a stale picture.
    @ObservationIgnored private var receivers: [String: [WeakConversation]] = [:]
    @ObservationIgnored private var receiversStale = true
    @ObservationIgnored private var receiversMoves = -1

    private struct WeakConversation {
        weak var value: ConversationModel?
    }

    /// Lets a normal chat receive its events and requests from this socket.
    func attach(_ conversation: ConversationModel) {
        gatewayChats = gatewayChats.filter { $0.value.value != nil }
        gatewayChats[ObjectIdentifier(conversation)] = WeakConversation(value: conversation)
    }

    /// A Bot Chat or attached chat by its id.
    func loadedConversation(id: UUID) -> ConversationModel? {
        allConversations.first { $0.id == id }
    }

    /// Every chat this socket serves: the Bot Chats and the attached normal chats.
    private var allConversations: [ConversationModel] {
        Array(conversations.values) + Array(chatConversations.values) + gatewayChats.values.compactMap(\.value)
    }

    /// The chats showing a runtime session, from `receivers`.
    private func chats(showing sessionID: String) -> [ConversationModel] {
        if receiversStale || receiversMoves != ConversationModel.runtimeSessionMoves {
            receiversMoves = ConversationModel.runtimeSessionMoves
            receiversStale = false
            var built: [String: [WeakConversation]] = [:]
            for conversation in allConversations {
                guard let runtime = conversation.runtimeSessionID else { continue }
                built[runtime, default: []].append(WeakConversation(value: conversation))
            }
            receivers = built
        }
        return receivers[sessionID]?.compactMap(\.value) ?? []
    }
    /// When each Bot's photo is fetched (`FacePhotoBook`).
    @ObservationIgnored private var photoBook = FacePhotoBook()
    /// Photo fetches, by their `photoBook` ticket.
    @ObservationIgnored private var photoTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var index: [String: BotProfile] = [:] {
        didSet {
            refreshMemberFaces()
            refreshBotSlots()
        }
    }
    /// Each Bot's own box for its row and tile, written only when its value changes: another Bot's
    /// photo, chats, read marks or work redraws neither (`docs/inbox.md` §2). One per listed Bot.
    @ObservationIgnored private var botSlots = RowSlots<String, BotSlot>()
    /// Each Bot's face and name as a group chat's row shows them, a box per Bot written only when
    /// they change: a roster read that moves something else (a chat's time) redraws no group row
    /// (`docs/inbox.md` §1). A box is made when a row first asks; a gateway has few Bots, so they stay.
    @ObservationIgnored private var memberFaces = RowSlots<String, MemberFace>()
    /// `photos` as of its last write, read where reading `photos` would make a row follow all of them.
    @ObservationIgnored private var shownPhotos: [String: String] = [:]
    @ObservationIgnored private var watermarks: [String: Double]
    /// The Bot Chat's read mark on the server (`last_read_at`, shared by every device), by profile
    /// name: as last fetched, or as far as this device's own mark is known to reach.
    @ObservationIgnored private var serverRead: [String: Double] = [:]
    /// When to ask again about the Bots' read marks (shared with the chats, `UnreadStore`).
    @ObservationIgnored private lazy var readRecheck = ReadRecheck { [weak self] now in self?.checkReadElsewhere(now: now) }
    /// Read Bots whose mark was last asked about, for Mark as Unread on another device.
    @ObservationIgnored private var readBotsCheckedAt = Date.distantPast
    /// The roster read again soon after Hermes' sessions moved (`rosterMayHaveMoved`).
    @ObservationIgnored private var rosterRecheck: Task<Void, Never>?
    @ObservationIgnored private var sessionsTick: Task<Void, Never>?
    @ObservationIgnored private var sessionsTickedAt = Date.distantPast
    @ObservationIgnored private var rosterRecheckedAt = Date.distantPast
    @ObservationIgnored private var sharingRead: Set<String> = []
    @ObservationIgnored private var readThrottle = ReadThrottle()
    @ObservationIgnored private var trailingRead: [String: Task<Void, Never>] = [:]
    #if os(macOS)
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    #endif
    @ObservationIgnored private var reconnectAttempts = 0
    @ObservationIgnored private var connectGeneration = 0
    @ObservationIgnored private var connectedAt: Date?
    /// When a working connection dropped: the first moments after that are "Reconnecting…", not "offline".
    @ObservationIgnored private var droppedAt: Date?
    @ObservationIgnored private var version: String?
    /// Reads the version alongside a connect, never in its way (`readVersion`).
    @ObservationIgnored private var versionTask: Task<Void, Never>?
    /// The backend run (`gateway.ready`'s `replay_epoch`) the version was read from.
    @ObservationIgnored private var versionEpoch: String?
    /// The `profiles.list` rows last kept on the device (`RosterCache`).
    @ObservationIgnored private var cachedRows: [JSONValue] = []
    /// The backend is there but slow (`BackendClient.isSlowAnswer`) while its machine's gateway
    /// answers: the Bots stay as they were and the status says the Mac is busy, not offline.
    private(set) var isBusy = false {
        didSet {
            guard isBusy != oldValue else { return }
            ConnectionLog.logger.notice("bots: \(self.isBusy ? "busy" : "no longer busy", privacy: .public)")
        }
    }
    /// A connect has waited a while and the backend says it's still starting the gateway
    /// (Hermes Agent 1.0, `docs/connecting-and-voice.md` §1): "Starting Hermes…", not "Connecting…".
    private(set) var isStartingHermes = false
    /// Asks `/api/status` beside a slow connect, never in its way (`watchForStartingHermes`).
    @ObservationIgnored private var startingProbe: Task<Void, Never>?
    /// Decides `isBusy` (`docs/connecting-and-voice.md` §3): the person's own turns are no sign,
    /// and busy clears by itself half a minute after the last sign once roster reads are quick.
    @ObservationIgnored private var busySignal = BusySignal()
    /// Wakes at `BusySignal.clearsAt`, so busy clears with nothing else going on.
    @ObservationIgnored private var busyClearing: Task<Void, Never>?
    @ObservationIgnored private var busySince: Date?
    @ObservationIgnored private var isTornDown = false
    /// The app is in the background: no polling, no reconnect loop.
    @ObservationIgnored private var isInBackground = false
    /// In the background on iOS, where nothing reconnects until the app is back (or a request
    /// needs the socket). A Mac with its windows closed keeps reconnecting: its socket carries
    /// the notifications.
    private var isAwayOnPhone: Bool {
        #if os(iOS)
        isInBackground
        #else
        false
        #endif
    }
    /// Watches the device's network so a new or returning route reconnects at once.
    @ObservationIgnored private var route: RouteWatcher?
    #if os(iOS)
    /// The app's time in the background, spent keeping the socket open (`didEnterBackground`).
    @ObservationIgnored private let backgroundHold = BackgroundActivity()
    #endif
    @ObservationIgnored private var connectStartedAt: Date?
    /// The socket is gone for a moment and coming back: it died while the app was away, failed
    /// its proof on coming back (`verify`), or closed as the Mac went to sleep. Meanwhile the Bots
    /// still count as connected: nothing on screen says otherwise for a few seconds after coming
    /// back, and what's asked of them waits for the new socket instead of failing (`request`).
    private(set) var isPaused = false {
        didSet { if isPaused != oldValue { syncConnected() } }
    }
    @ObservationIgnored private var resumeDeadline: Task<Void, Never>?
    /// Requests waiting for the socket to come back from a pause.
    @ObservationIgnored private var socketWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Pins and hides shown before the gateway has them (`saveFlag`), by Bot then key; `.null`
    /// means the flag goes. The token is the call's: a later Pin or Unpin of the same Bot owns it.
    @ObservationIgnored private var pendingFlags: [String: [String: (value: JSONValue, token: UUID)]] = [:]
    /// Messages waiting for the Bots to be connected at all (`untilConnected`).
    @ObservationIgnored private var connectedWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// The socket is being proven after the app came back or the route changed (`verify`):
    /// requests wait for the outcome rather than go out on a link that may be dead.
    @ObservationIgnored private var verification: Task<Void, Never>?
    @ObservationIgnored private var verificationGeneration = 0
    /// A replacement socket is connecting alongside one being proven: its failure decides nothing
    /// on its own (`verify` does).
    @ObservationIgnored private var isReplacingSocket = false
    /// After coming back, how long the new socket may take before the app says "Reconnecting…".
    static let resumeWindow: Duration = .seconds(6)
    @ObservationIgnored weak var workspace: BotWorkspace?

    /// The gateway's hosted group chats.
    @ObservationIgnored private(set) lazy var groupRooms = GroupRooms(roster: self)
    /// New Group Chat is showing.
    var isCreatingGroup = false

    /// Serializes Keychain credential writes with link changes and teardown so a superseded
    /// client's delayed token refresh never overwrites another destination's credential.
    @ObservationIgnored private let credentialGate: BackendCredentialGate

    init(botID: UUID, link: BackendLink, credential: BackendCredential?, store: BotStore) {
        self.botID = botID
        self.link = link
        self.store = store
        let gate = BackendCredentialGate(url: link.url)
        self.credentialGate = gate
        self.client = Self.makeClient(
            botID: botID, link: link, credential: credential, store: store,
            gate: gate, generation: gate.currentGeneration
        )
        watermarks = UserDefaults.standard.dictionary(forKey: Self.watermarkKey(botID)) as? [String: Double] ?? [:]
        folds = RosterFolds(folded: Set(UserDefaults.standard.stringArray(forKey: Self.foldsKey(botID)) ?? []))
        freshStarts = (UserDefaults.standard.dictionary(forKey: Self.freshStartsKey(botID)) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
        #if os(macOS)
        // Coming to the front with a Bot Chat open is reading it (`isInFront`).
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.readMayHaveMoved() // read on the phone in the meantime
                // A reconnect waiting out the slower backoff behind other apps goes now.
                if self.reconnectTask != nil { self.retryNow() }
            }
        }
        #endif
        // A photo memory pressure dropped is fetched again when a face next asks for it.
        FaceImageCache.refetch(scope: botID.uuidString) { [weak self] key in self?.photoMissed(key) }
        restoreChatState()
        restoreCachedRoster()
    }

    /// The roster this device saw last, shown until the live one arrives: an app iOS ended in the
    /// background opens on its Bots while the socket connects.
    private func restoreCachedRoster() {
        let link = link
        Task { [weak self, botID] in
            guard let rows = await RosterCache.load(botID), let self,
                  !self.isTornDown, self.link == link, self.load.showCached() else { return }
            self.cachedRows = rows
            // Only the list: whether a Bot is there, online, busy or working is the gateway's to say.
            self.apply(rows.map(BotProfile.init(json:)).filter { !$0.name.isEmpty }, fromGateway: false)
            self.updateUnread()
            self.loadPhotos()
            LaunchTrace.mark("cached Bots shown (\(rows.count))", id: "cached Bots")
            // Connected when the app last ran: its first moments read "Reconnecting…", like a drop's
            // (`reconnectGrace`), not offline at the first failed try.
            if self.socket == nil, self.droppedAt == nil {
                self.droppedAt = .now
                if self.state.isFailed { self.state = .connecting }
            }
        }
    }

    deinit {
        credentialGate.invalidate()
    }

    private static func makeClient(
        botID: UUID, link: BackendLink, credential: BackendCredential?, store: BotStore,
        gate: BackendCredentialGate, generation: UInt64
    ) -> BackendClient {
        let expectedURL = link.url
        // An Automatic link's token changes whenever the backend restarts: a refusal reads it again
        // and asks once more before Bot Mode shows the sign-in as refused (`docs/setup.md` §4.1).
        return BackendClient(baseURL: expectedURL, credential: credential, rereadsSessionToken: link.signIn == .automatic) { credential in
            // Serialize Keychain writes on MainActor with Edit Gateway (`AppModel.updateBot`) and
            // reject callbacks from any superseded client or destination.
            Task { @MainActor in
                _ = gate.persistIfCurrent(generation: generation, expectedURL: expectedURL) {
                    try? store.setBackendCredential(credential, for: botID)
                }
            }
        }
    }

    /// What Check Again probes this backend with (`docs/errors.md` §3.1).
    func checkEnvironment(signsIn: Bool) -> ConnectionCheck.Environment {
        .backend(client, signsIn: signsIn, saved: { [weak self] in try await self?.readableCredential() })
    }

    /// The saved sign-in, or nil when the Keychain answered that none is; throws when it refused.
    private func readableCredential() throws -> BackendCredential? {
        if let saved = savedCredential() { return saved }
        guard let bot = workspace?.bot, !store.foundNone(.backendCredential, for: bot) else { return nil }
        throw HermesError.keychainUnavailable(status: store.refusedStatus(.backendCredential, for: bot))
    }

    /// The saved sign-in, read only for the addresses it was saved for (`AppModel.backendCredential`).
    private func savedCredential() -> BackendCredential? {
        guard let bot = workspace?.bot, bot.backend == link else { return nil }
        if let saved = workspace?.app?.backendCredential(for: bot) { return saved }
        // The read put back addresses bots.json had changed: it's read again for those.
        guard let current = workspace?.bot, current != bot, current.backend == link else { return nil }
        return workspace?.app?.backendCredential(for: current)
    }

    private static func watermarkKey(_ id: UUID) -> String { "botWatermarks.\(id.uuidString)" }
    private static func foldsKey(_ id: UUID) -> String { "rosterFolds.\(id.uuidString)" }

    // MARK: - Roster

    /// Pinned first, then by each row's time, then by title (`docs/bots-groups-skills.md` §1.2).
    private func rosterOrder(_ bots: [BotProfile]) -> [BotProfile] {
        let byTitle = bots.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return RowTime.ordered(byTitle, pinned: \.meta.isPinned) { self.rowTime(for: $0) }
    }

    /// A Bot's time on its row, its tile and in the order (`RowTime`): its last line's message,
    /// standing at the Bot Chat's activity only while a turn runs there. A routine's run in a
    /// session of its own, or opening the chat, moves nothing.
    func rowTime(for bot: BotProfile) -> Date? {
        let key = UnreadStore.botKey(bot.name)
        return bot.rowTime(line: workspace?.unread.lastLine(for: key), live: workspace?.activity.state(for: key)?.isLive == true)
    }

    /// Rows' times moved (a last line was read, a turn started or ended): the roster in order again.
    func reorder() {
        let visible = rosterOrder(profiles.filter { !$0.meta.isHidden })
        let hidden = rosterOrder(profiles.filter(\.meta.isHidden))
        if visible != visibleBots { visibleBots = visible }
        if hidden != hiddenBots { hiddenBots = hidden }
    }

    func bot(named name: String) -> BotProfile? {
        botSlot(name).profile
    }

    /// Each Bot's own chat by session id (its first and its newest, and the one open here) to the
    /// Bot: what a notification about it opens (`PushShared.botChats`).
    var botChats: [String: String] {
        var chats: [String: String] = [:]
        for bot in profiles {
            guard let chat = bot.canonicalSession else { continue }
            chats[chat.id] = bot.name
            chats[chat.resolvedID] = bot.name
        }
        for (name, conversation) in conversations {
            if let open = conversation.sessionID { chats[open] = name }
        }
        return chats
    }

    /// Each Bot's other chats by session id (the listed ones, and those opened here this launch)
    /// to the Bot: a notification or Live Activity about one opens it on Bots
    /// (`PushShared.botOtherChats`). A Bot's own chat isn't here; `botChats` has it.
    var botOtherChats: [String: String] {
        var chats: [String: String] = [:]
        for (name, list) in otherChats {
            for chat in list { chats[chat.id] = name }
        }
        for (key, conversation) in chatConversations {
            guard let name = BotChats.parse(key: key)?.bot, let id = conversation.sessionID else { continue }
            chats[id] = name
        }
        let own = botChats
        return chats.filter { own[$0.key] == nil }
    }

    /// The Bot behind a handle (`hermes` is the primary profile).
    func bot(handle: String) -> BotProfile? {
        index[handle] ?? profiles.first { $0.handle == handle }
    }

    func isActive(_ name: String) -> Bool {
        botSlot(name).active
    }

    /// The Bot has news the person hasn't seen, followed for that Bot alone.
    func isUnread(_ name: String) -> Bool {
        botSlot(name).unread
    }

    func appearance(for bot: BotProfile) -> BotAppearance {
        let slot = botSlot(bot.name)
        return BotAppearance(
            profile: bot.name,
            shape: bot.meta.shape,
            color: bot.meta.color,
            image: slot.photo,
            customized: bot.meta.isCustom
        )
    }

    /// The Bot's own box (`BotSlot`). A listed Bot's is made when the list arrives, so a row
    /// reading it follows nothing else; any other is made on first ask.
    func botSlot(_ name: String) -> BotSlot {
        botSlots.slot(for: name) { makeBotSlot(name) }
    }

    /// A Bot's other chats, newest first, followed for that Bot alone.
    func chats(of name: String) -> [BotOtherChat] {
        botSlot(name).otherChats
    }

    private func makeBotSlot(_ name: String) -> BotSlot {
        let slot = BotSlot()
        slot.profile = index[name]
        slot.photo = photos[name]
        slot.otherChats = otherChats[name] ?? []
        slot.readMarks = readMarks(of: name)
        slot.openChatKey = BotChats.openKey(openChatKey, of: name)
        slot.elsewhere = runningElsewhere[name]
        slot.working = workingNames.contains(name)
        slot.active = activeNames.contains(name)
        slot.unread = unread.contains(name)
        slot.isHidden = index[name]?.meta.isHidden == true
        return slot
    }

    /// A box for every listed Bot, the gone ones dropped, and who's hidden.
    private func refreshBotSlots() {
        for name in index.keys where botSlots[name] == nil {
            _ = botSlots.slot(for: name) { makeBotSlot(name) }
        }
        if !index.isEmpty { botSlots.prune(keeping: Set(index.keys)) }
        let keys = Array(botSlots.keys)
        botSlots.update(\.profile, for: keys) { self.index[$0] }
        botSlots.update(\.isHidden, for: keys) { self.index[$0]?.meta.isHidden == true }
    }

    /// The read marks of one Bot's other chats, by chat key.
    private func readMarks(of name: String) -> [String: Date] {
        BotChats.share(of: name, in: chatReadMarks)
    }

    private static func appearance(for bot: BotProfile, photos: [String: String]) -> BotAppearance {
        BotAppearance(
            profile: bot.name,
            shape: bot.meta.shape,
            color: bot.meta.color,
            image: photos[bot.name],
            customized: bot.meta.isCustom
        )
    }

    /// The face and name a group chat's row shows for one of its members: the row follows that
    /// Bot's box alone, not the whole roster.
    func memberFace(named name: String) -> MemberFace {
        memberFaces.slot(for: name) {
            let bot = index[name]
            return MemberFace(appearance: bot.map { Self.appearance(for: $0, photos: shownPhotos) }, title: bot?.title)
        }
    }

    private func refreshMemberFaces() {
        let keys = Array(memberFaces.keys)
        memberFaces.update(\.appearance, for: keys) { name in
            index[name].map { Self.appearance(for: $0, photos: shownPhotos) }
        }
        memberFaces.update(\.title, for: keys) { index[$0]?.title }
    }

    /// A turn is streaming in this Bot's chat here.
    /// Bot Chats opened this launch, by profile name.
    var botConversations: [String: ConversationModel] { conversations }

    func chatIsWorking(_ name: String) -> Bool {
        conversations[name]?.isWorking ?? false
    }

    /// What its running turn is doing ("Running a command…"), when one runs here, or the one it
    /// runs answering another Bot ("Answering CORE") or following up on a routine.
    func workingStatus(_ name: String) -> String? {
        if let conversation = conversations[name], conversation.isWorking { return conversation.liveStatus }
        guard let turn = botSlot(name).elsewhere else { return nil }
        if let tool = turn.runningTool { return ToolDescriptor.describe(tool).activeTitle }
        if let sender = turn.answering { return String(localized: "Answering \(sender)") }
        return turn.routine.map { String(localized: "Following up on \($0)") }
    }

    /// Thinking in its Bot Chat here, answering another Bot elsewhere, or a background worker of
    /// its is beating.
    func isBusy(_ name: String) -> Bool {
        let slot = botSlot(name)
        return conversations[name]?.isWorking == true || slot.elsewhere != nil || slot.working
    }

    /// The face a Bot shows on the grid and in rosters (`docs/bot-faces.md` §3): its chat's turn
    /// (thinking, working), working while a background worker runs, asleep when Bot Mode is
    /// offline or the Bot is hidden.
    func faceMood(for name: String) -> BotMood {
        guard isConnected else { return .sleeping }
        if let mood = conversations[name]?.turnMood, mood != .idle { return mood }
        let slot = botSlot(name)
        if slot.elsewhere != nil || slot.working { return .working }
        // Another of its chats running works the face too (`docs/bots-groups-skills.md` §1.2b).
        if anyChatRunning(name) { return .working }
        if slot.isHidden { return .sleeping }
        return .idle
    }

    // MARK: - Connection

    /// Replaces the live `BackendClient` with a fresh one carrying `credential`, invalidating the
    /// superseded client and advancing the credential persistence gate.
    private func replaceClient(with credential: BackendCredential?) {
        let previousClient = client
        Task { await previousClient.invalidate() }
        let generation = credentialGate.activate(url: link.url)
        client = Self.makeClient(
            botID: botID, link: link, credential: credential, store: store,
            gate: credentialGate, generation: generation
        )
    }

    /// Swaps in a new address or sign-in method. `stopped` when Edit Gateway saved one that can't
    /// work: Bot Mode starts stopped instead of connecting (`docs/setup.md` §4.1).
    func update(link: BackendLink, stopped: BotModeStop? = nil, reloadCredential: Bool = false) {
        guard link != self.link else {
            if reloadCredential {
                disconnect()
                replaceClient(with: savedCredential())
                stop = nil
                if let stopped {
                    stayStopped(stopped)
                } else {
                    connectIfNeeded()
                }
            } else if let stopped {
                stayStopped(stopped)
            }
            return
        }
        self.link = link
        disconnect()
        replaceClient(with: savedCredential())
        profiles = []
        visibleBots = []
        hiddenBots = []
        index = [:]
        photos = [:]
        photoBook.reset()
        load.reset()
        version = nil
        versionEpoch = nil
        cachedRows = []
        turnBook = BotTurnBook()
        RosterCache.remove(botID)
        stop = nil // a new address or sign-in, with a new client
        refreshProblem = nil
        if let stopped {
            stayStopped(stopped)
        } else {
            connectIfNeeded()
        }
    }

    /// Edit Gateway saved an address or sign-in that the backend already turned down: nothing
    /// is sent until the sign-in, the address or Bot Mode changes, or Check Again.
    func stayStopped(_ stop: BotModeStop) {
        disconnect()
        stopTrying(stop)
    }

    /// - Parameter quietly: a retry in the background: Bots that are offline stay "offline" until
    ///   they're back, rather than flickering to "Connecting…" on every attempt.
    func connectIfNeeded(quietly: Bool = false) {
        guard !isTornDown, stop == nil, socket == nil, connectTask == nil else { return }
        watchNetwork()
        startConnect(quietly: quietly)
    }

    /// Connect now, skipping any backoff wait: the person asked (Retry, Reload), or the
    /// network just came back.
    func retryNow() {
        guard !isTornDown, !isAwayOnPhone, stop == nil, socket == nil else { return }
        reconnectAttempts = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        if connectTask == nil { startConnect() }
    }

    private func watchNetwork() {
        guard route == nil else { return }
        route = RouteWatcher { [weak self] cameBack in
            self?.routeChanged(cameBack: cameBack)
        }
    }

    /// Without a socket, connect now rather than after the backoff; with one, prove it still
    /// works: a socket opened over the old route usually dies without a close and would look
    /// healthy until the heartbeat gives up on it.
    private func routeChanged(cameBack: Bool) {
        guard !isTornDown, !isAwayOnPhone, stop == nil else { return }
        reconnectAttempts = 0
        if let socket {
            verify(socket, heardWithin: 0)
            return
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        if let connectStartedAt, connectTask != nil {
            // An attempt in flight keeps going. Only one that started while the network was gone
            // and is still hanging gets replaced.
            guard cameBack, Date.now.timeIntervalSince(connectStartedAt) > 5 else { return }
        }
        startConnect()
    }

    /// One tracked connect at a time; a superseded attempt discards what it opened.
    private func startConnect(quietly: Bool = false) {
        connectTask?.cancel()
        connectStartedAt = .now
        connectGeneration += 1
        let generation = connectGeneration
        connectTask = Task { [weak self] in
            await self?.connect(generation: generation, quietly: quietly)
            if self?.connectGeneration == generation { self?.connectTask = nil }
        }
    }

    private func connect(generation: Int, quietly: Bool) async {
        reconnectTask?.cancel()
        if !state.isOnline, !(quietly && state.isFailed) { state = .connecting }
        func isCurrent() -> Bool { generation == connectGeneration && !Task.isCancelled && !isTornDown }
        do {
            if await client.credential == nil, let saved = savedCredential() {
                // Unreadable as the app started (a locked Keychain), and readable now.
                replaceClient(with: saved)
            }
            guard isCurrent() else { return }
            if await client.credential == nil {
                // Addresses the Keychain can't confirm yet, or a sign-in it refused to read: Bot
                // Mode waits for them, rather than signing in wherever bots.json points or asking
                // for a sign-in that is saved. The gateway's retries try again.
                // The refused status goes with it, so a locked device says so (`bot.keychain`).
                let bot = workspace?.bot
                guard let bot, store.foundNone(.backendCredential, for: bot) else {
                    let status = bot.flatMap { store.refusedStatus(.backendCredential, for: $0) }
                    state = .failed(Problem.of(HermesError.keychainUnavailable(status: status), in: problemContext))
                    return
                }
                guard link.signIn == .automatic else {
                    state = .signInRequired(Problem.botSignInMissing(in: problemContext))
                    return
                }
                _ = try await client.discoverSessionToken()
            }
            watchForStartingHermes(generation: generation)
            let socket: GatewaySocket
            do {
                socket = try await client.connectGatewaySocket()
                endStartingWatch()
            } catch {
                endStartingWatch()
                throw error
            }
            guard isCurrent() else {
                await socket.close()
                return
            }
            if let previous = self.socket, previous !== socket {
                Task { await previous.close() }
            }
            self.socket = socket
            // Quiet for minutes while the gateway on the same machine answers: the dashboard is
            // frozen, not gone. A new socket would wait on the same loop, so this one is kept, and
            // the status says the Mac is busy rather than a plain "Connected" (the next roster read
            // that comes back clears it).
            await socket.keepOpenWhile { [weak self, weak workspace] in
                let there = await workspace?.gatewayAnswers() ?? false
                if there { await self?.socketStalled(socket) }
                return there
            }
            if let connectStartedAt {
                ConnectionLog.logger.notice("bots: socket open in \(Int(Date.now.timeIntervalSince(connectStartedAt) * 1000))ms\(self.isPaused ? " (after a pause)" : "", privacy: .public)")
            }
            connectedAt = .now
            droppedAt = nil
            state = .online(version: version)
            refreshProblem = nil // the last socket's; this one's first read is on its way
            LaunchTrace.mark("Bot Mode socket open")
            // Even when `state` didn't change (a reconnect from online): what waits goes now.
            resumeConnectedWaiters()
            // Once per backend run: a restart (a new replay epoch) may be a new version.
            let epoch = await socket.replayEpoch
            if version == nil || epoch != versionEpoch { readVersion(generation: generation, epoch: epoch) }
            endPause()
            startPump(socket)
            // The chats first: a reply running in the open one streams again now, not after the
            // roster and the group rooms, which a busy Mac can take minutes over.
            let onScreen = workspace?.currentConversation
            for conversation in allConversations {
                if conversation === onScreen {
                    conversation.botChatReconnected()
                } else {
                    conversation.reconnectedOutOfSight()
                }
            }
            await refresh()
            guard isCurrent() else { return }
            // Away (a request brought the socket back for a notification): no polling until the
            // app is back (`resume`, `didBecomeActive`).
            if !isInBackground {
                startPolling()
                workspace?.projects.connected()
                workspace?.unread.connected()
                workspace?.plugins.connected()
                workspace?.setup.connected()
                groupRooms.connected()
                workspace?.widgets.socketConnected()
            }
            // Bot Mode runs on the gateway's machine: back for one, likely back for the other.
            if let workspace, workspace.connection.isFailed {
                Task { await workspace.connect(quietly: true) }
            }
        } catch is CancellationError {
        } catch {
            guard isCurrent() else { return }
            // The backend refused the sign-in, on the socket or a request, after the one re-read
            // of an Automatic link's token: stop until Check Again or a new sign-in, rather than
            // knock and read the start page every few seconds (`docs/setup.md` §4.1).
            if (error as? BackendClient.Failure) == .signInRequired, await client.isRefused {
                guard isCurrent() else { return }
                endPause()
                stopTrying(.refused)
                return
            }
            // The gateway's API server refuses every Bot Mode request alike, and a backend that
            // withholds its session token (Webapp, or Hermes 1.0+ off loopback) can't sign in by
            // itself: one look at what answers there, then stop with `.wrongServer`,
            // `.tokenWithheld` (when ungated) or `.refused` (when gated), rather than retry every
            // 15 seconds (`docs/setup.md` §4.1).
            if Self.mayBeWrongServer(error) {
                let check = try? await client.check()
                guard isCurrent() else { return }
                if let check {
                    let tokenNotFound = (error as? BackendClient.Failure) == .tokenNotFound
                    if let stop = BotModeStop.after(check, signInRefused: false, tokenNotFound: tokenNotFound) {
                        endPause()
                        stopTrying(stop)
                        return
                    }
                    if link.signIn == .automatic, Self.mayNeedPassword(error),
                       case .backend(let signIns, _) = check, !signIns.contains(.automatic) {
                        endPause()
                        stopTrying(.refused)
                        return
                    }
                }
            } else if link.signIn == .automatic, Self.mayNeedPassword(error), await backendAsksForSignIn() {
                // Linked to sign in by itself, but the backend is gated: it refuses Bot Mode until a
                // token or a password is chosen in Edit Gateway, so stop here (`docs/setup.md` §4.1).
                guard isCurrent() else { return }
                endPause()
                stopTrying(.refused)
                return
            }
            handleConnectFailure(error)
        }
    }

    /// A cold Hermes Agent 1.0 backend holds a new socket until its gateway is up, up to a minute
    /// (`web_server_session_relay.py` `_SETTLE_S`). Connecting never waits for `/api/status`, the
    /// dashboard's slowest call, so it's read beside a connect that's still waiting after a few
    /// seconds, and again every few while it waits.
    private func watchForStartingHermes(generation: Int) {
        startingProbe?.cancel()
        let client = client
        startingProbe = Task { [weak self] in
            try? await Task.sleep(for: Self.startingProbeDelay)
            while !Task.isCancelled {
                let starting = (try? await client.status())?.gatewayStarting ?? false
                guard !Task.isCancelled, let self, generation == self.connectGeneration, !self.state.isOnline else { return }
                if self.isStartingHermes != starting { self.isStartingHermes = starting }
                try? await Task.sleep(for: Self.startingProbeDelay)
            }
        }
    }

    private func endStartingWatch() {
        startingProbe?.cancel()
        startingProbe = nil
        isStartingHermes = false
    }

    private static let startingProbeDelay = Duration.seconds(4)

    /// A refusal that a backend with a password gives a client signing in by itself.
    private static func mayNeedPassword(_ error: any Error) -> Bool {
        if let failure = error as? BackendClient.Failure {
            return failure == .tokenNotFound || failure == .signInRequired || failure == .invalidCredentials
        }
        if (error as? GatewaySocket.Failure)?.closeKind == .signInRefused { return true }
        return false
    }

    /// A refusal that an address other than Hermes's backend gives: a route it doesn't have, a
    /// page that isn't Hermes's.
    private static func mayBeWrongServer(_ error: any Error) -> Bool {
        switch error as? BackendClient.Failure {
        case .notHermes?, .tokenNotFound?: true
        case .http(let status, _)?: status == 404 || status == 405
        default: false
        }
    }

    /// Bot Mode stops trying (`stop`): nothing more goes to the backend, and no Bot Chat says
    /// it's reconnecting, until the person acts.
    private func stopTrying(_ stop: BotModeStop) {
        self.stop = stop
        reconnectTask?.cancel()
        reconnectTask = nil
        let client = client
        refusing = Task { await client.refuse() }
        switch stop {
        case .refused:
            state = .signInRequired(Problem.botRefused(in: problemContext))
        case .wrongServer:
            state = .failed(Problem.botWrongServer(address: link.displayAddress, in: problemContext))
        case .tokenWithheld:
            state = .signInRequired(Problem.of(BackendClient.Failure.tokenNotFound, in: problemContext))
        }
        for conversation in allConversations {
            conversation.botChatWaitsForSignIn()
        }
    }

    /// `/api/status.auth_required`, which answers before any sign-in.
    private func backendAsksForSignIn() async -> Bool {
        (try? await client.status())?.authRequired == true
    }

    /// Hermes's version, for "Connected · Hermes 0.21.6". `/api/status` is the dashboard's slowest
    /// call on a busy Mac (it asks the gateway, every profile, memory and disk), and a proxy in
    /// front of it gives up after 30 s with a 502: a connect that waited for it came back from the
    /// background to "Reconnecting…" and a Bots screen that never filled. The socket doesn't need
    /// it, so it's read once the socket is open, and shows when it lands.
    private func readVersion(generation: Int, epoch: String?) {
        versionTask?.cancel()
        let client = client
        versionTask = Task { [weak self] in
            guard let status = try? await client.status(), let self, !Task.isCancelled,
                  generation == self.connectGeneration else { return }
            self.version = status.version
            self.versionEpoch = epoch
            if self.state.isOnline { self.state = .online(version: status.version) }
        }
    }

    /// Hermes's version for something that depends on it (how large a file it takes,
    /// `FileUpload.limit`): the read that runs beside the connect, waited for up to `timeout`.
    /// Nil when it hasn't landed by then.
    func hermesVersion(waitingUpTo timeout: Duration) async -> String? {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while version == nil, versionTask != nil, clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return version
    }

    private func handleConnectFailure(_ error: any Error) {
        if isReplacingSocket, !Self.needsThePerson(error, link: link) {
            return // the socket being proven may still answer (`verify`)
        }
        if isPaused, !Self.needsThePerson(error, link: link) {
            // Coming back from a pause (or still away): try again soon, still "connected" until the
            // resume window is up (`resumeTookTooLong`).
            scheduleReconnect()
            return
        }
        endPause()
        if let failure = error as? BackendClient.Failure {
            switch failure {
            case .signInRequired, .invalidCredentials:
                if link.signIn != .automatic {
                    // A sign-in that was refused once is refused every time.
                    stopTrying(.refused)
                    return
                }
            case .tokenNotFound, .notHermes:
                state = .failed(Problem.of(failure, in: problemContext))
                // This address listed Bots before, so a Wi-Fi sign-in page or a proxy is likelier
                // than a wrong one: it's looked at again, as after any network error.
                if hasLoaded { scheduleReconnect() }
                return
            default:
                break
            }
        }
        if (error as? GatewaySocket.Failure)?.closeKind == .signInRefused, link.signIn != .automatic {
            stopTrying(.refused)
            return
        }
        // Hermes answered, but its gateway isn't running (4513, `docs/errors.md` §7.5). One on its
        // way up retries as usual under its own card; a stopped one gets no reconnect loop, only
        // a look at `/api/status` every 15 s, and connects once the relay is back or a gateway
        // that stalled runs again (which the relay's verdict never says by itself).
        if let kind = (error as? GatewaySocket.Failure)?.closeKind, case .gatewayUnavailable(let reason) = kind {
            state = .failed(Problem.gatewayUnavailable(reason: reason, in: problemContext))
            if kind.gatewayStarting {
                scheduleReconnect()
            } else {
                watchForGateway()
            }
            return
        }
        // Hermes refused this device's origin (4403): only the person can change that on its
        // host, so no reconnect loop until Check Again (`docs/errors.md` §7.2).
        if (error as? GatewaySocket.Failure)?.closeKind == .originRefused {
            state = .failed(Problem.of(error, in: problemContext))
            reconnectTask?.cancel()
            reconnectTask = nil
            return
        }
        // The access gateway in front wants a sign-in or a token: retrying can't get through.
        // Signing in again reconnects (`BotWorkspace.update`, `reconnectNow`).
        if let refusal = error as? HermesError, refusal.waitsForAccess {
            waitForAccess(refusal)
            return
        }
        // Slow, not gone: a proxy's 502 or a timeout while the gateway on the same machine still
        // answers. The Bots stay listed and the status says the Mac is busy; only after
        // `busyGiveUp` without one answer does it call them offline.
        if BackendClient.isSlowAnswer(error), workspace?.connection.isFailed != true {
            markBusy()
            // A gateway known to be busy too (`BotWorkspace.isBusy`) explains it: the whole Mac is
            // loaded, and the Bots stay "busy" for as long as it is.
            if let busySince, Date.now.timeIntervalSince(busySince) < Self.busyGiveUp || workspace?.isBusy == true {
                if !state.isOnline { state = .connecting }
                scheduleReconnect()
                return
            }
            state = .failed(Problem.botBusyGiveUp(last: Problem.of(error, in: problemContext), in: problemContext))
            scheduleReconnect()
            return
        }
        // A blip (a tunnel, a Wi-Fi handover, a backend restart) usually heals in seconds: keep
        // saying "Reconnecting…" for a while before calling the Bots offline.
        if hasLoaded, let droppedAt, Date.now.timeIntervalSince(droppedAt) < Self.reconnectGrace {
            state = .connecting
        } else if let blocked = route?.blocked {
            // A setting, not the network: say which.
            state = .failed(Problem.of(HermesError.unreachable(host: link.url.host() ?? "", reason: blocked.reason), in: problemContext))
        } else {
            state = .failed(Problem.of(error, in: problemContext))
            explainLocalNetwork(error)
        }
        scheduleReconnect()
    }

    /// Says Local Network is off for Hermes when that's why the backend can't be reached (§5,
    /// `conn.localNetwork`). The check takes a moment, so it replaces the failure only while the
    /// roster still shows it.
    private func explainLocalNetwork(_ error: any Error) {
        let shown = state
        let url = link.url
        Task { [weak self] in
            let explained = await LocalNetworkAccess.explaining(error, reaching: url)
            guard let self, case .unreachable(_, .localNetworkDenied)? = explained as? HermesError,
                  self.state == shown else { return }
            self.state = .failed(Problem.of(explained, in: self.problemContext))
        }
    }

    /// The access gateway wants a sign-in: no retry until it's done, and no Bot chat says it's
    /// reconnecting meanwhile (`docs/connecting-and-voice.md` §11.10).
    private func waitForAccess(_ refusal: HermesError) {
        state = .failed(Problem.of(refusal, in: problemContext))
        for conversation in allConversations {
            conversation.botChatWaitsForSignIn()
        }
    }

    static let reconnectGrace: TimeInterval = 20
    /// How long a slow backend is called busy before the Bots are called offline.
    static let busyGiveUp: TimeInterval = 300
    /// How long a send waits for its answer on an open socket: as long as the socket waits out a
    /// frozen backend (`GatewaySocket.longestStall`). A socket that dies fails it at once.
    static let patientTimeout: Duration = .seconds(600)

    private func markBusy() {
        if busySince == nil { busySince = .now }
        updateBusy { $0.sign() }
    }

    /// The socket has heard nothing for over a minute while the gateway's machine is there.
    private func socketStalled(_ stalled: GatewaySocket) {
        // Busy, without starting `busyGiveUp`'s clock: only a failed connect starts that, and the
        // next roster read that comes back clears both.
        guard socket === stalled else { return }
        updateBusy { $0.sign() }
    }

    /// Changes `busySignal`, shows what it decides, and wakes when busy would clear by itself.
    /// Not busy any more, `busyGiveUp`'s clock starts over.
    private func updateBusy(_ change: (inout BusySignal) -> Void) {
        change(&busySignal)
        busySignal.settle()
        if !busySignal.isBusy { busySince = nil }
        if busySignal.isBusy != isBusy { isBusy = busySignal.isBusy }
        busyClearing?.cancel()
        busyClearing = nil
        guard let clearsAt = busySignal.clearsAt else { return }
        busyClearing = Task { [weak self] in
            try? await Task.sleep(until: clearsAt, clock: .continuous)
            guard !Task.isCancelled else { return }
            self?.updateBusy { _ in }
        }
    }

    /// The person's own turns, in Bot Chats or on the gateway, started or all ended
    /// (`BotWorkspace.ownTurnChanged`).
    func ownTurn(running: Bool) {
        // Torn down, its chats' `cancelAll` still recounts: nothing should wake for busy then.
        guard !isTornDown else { return }
        updateBusy { $0.ownTurn(running: running) }
    }

    /// A refusal no retry fixes: a sign-in, a missing token, not a Hermes backend, an access
    /// gateway's sign-in.
    private static func needsThePerson(_ error: any Error, link: BackendLink) -> Bool {
        if let error = error as? HermesError { return error.waitsForAccess }
        if let failure = error as? BackendClient.Failure {
            switch failure {
            case .signInRequired, .invalidCredentials: return link.signIn != .automatic
            case .tokenNotFound, .notHermes: return true
            default: return false
            }
        }
        if (error as? GatewaySocket.Failure)?.closeKind == .signInRefused {
            return link.signIn != .automatic
        }
        return false
    }

    /// `host` is the backend's, named in what reaching it failed with; without one it's "the
    /// Hermes backend".
    nonisolated static func describe(_ error: any Error, host: String? = nil) -> String {
        if let error = error as? HermesError { return error.errorDescription ?? "" }
        if let error = error as? any LocalizedError, let description = error.errorDescription { return description }
        if let error = error as? URLError {
            let host = host.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "the Hermes backend")
            return HermesError.from(urlError: error, host: host).errorDescription ?? error.localizedDescription
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain || nsError.domain == "kNWErrorDomainPOSIX" {
            // "Socket is not connected", "Connection reset by peer": the network, not Hermes.
            return String(localized: "Can't reach the Hermes backend right now.")
        }
        return error.localizedDescription
    }

    /// Waits for a stopped gateway to come back: `/api/status` every 15 s, a connect once its
    /// `session_relay` isn't down any more, or once a gateway that stalled runs again
    /// (`BackendStatus.relayTakesSockets`). Check Again (`reconnectNow`) tries at once.
    private func watchForGateway() {
        guard !isTornDown, !isAwayOnPhone, stop == nil else { return }
        reconnectTask?.cancel()
        let client = client
        reconnectTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.gatewayWatchInterval)
                guard !Task.isCancelled else { return }
                guard let status = try? await client.status(), status.relayTakesSockets else { continue }
                guard !Task.isCancelled, let self else { return }
                self.reconnectTask = nil
                self.connectIfNeeded(quietly: true)
                return
            }
        }
    }

    static let gatewayWatchInterval = Duration.seconds(15)

    private func scheduleReconnect() {
        guard !isTornDown, !isAwayOnPhone, stop == nil else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        // No route at all: nothing to try until there is one (`routeChanged` connects then).
        guard route?.isUp != false else {
            ConnectionLog.logger.notice("bots: no network, reconnecting when it's back")
            return
        }
        reconnectAttempts += 1
        // 0.5, 1, 2, 4, 8, then every 15 s (60 s while the Mac app is behind other apps; coming to
        // the front reconnects at once), with jitter so devices don't reconnect in lockstep.
        // Coming back from a pause, at most a second apart: the resume window is short.
        let cap: Double = isPaused ? 1 : AppPresence.isInBack ? 60 : 15
        let base = min(cap, 0.5 * pow(2, Double(min(reconnectAttempts - 1, 7))))
        let delay = base * Double.random(in: 0.8...1.2)
        ConnectionLog.logger.notice("bots: reconnect \(self.reconnectAttempts) in \(delay, format: .fixed(precision: 1))s")
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connectIfNeeded(quietly: true)
        }
    }

    /// Pasted token sign-in.
    func signIn(token: String) async throws {
        await client.useSessionToken(token)
        try store.setBackendCredential(.sessionToken(token), for: botID)
        await reconnectNow()
    }

    /// Username and password sign-in (the dashboard's `basic` provider).
    func signIn(username: String, password: String) async throws {
        try await client.signIn(username: username, password: password)
        await reconnectNow()
    }

    /// Connect again now. Also lifts a `stop` and picks up any updated Keychain credential (from
    /// Edit Sign-In, Edit Gateway, or re-pairing): this is Check Again, Retry and a new sign-in.
    func reconnectNow(reloadCredential: Bool = false) async {
        await refusing?.value
        let current = await client.credential
        let saved = savedCredential()
        let shouldReplace = reloadCredential || (saved != nil && saved != current)
        if shouldReplace {
            stop = nil
            disconnect()
            replaceClient(with: saved)
        } else {
            let refused = await client.isRefused
            if stop != nil || refused {
                stop = nil
                await client.allowRequests()
            }
            disconnect()
        }
        reconnectAttempts = 0
        startConnect()
        await connectTask?.value
    }

    func disconnect() {
        connectGeneration += 1 // any connect in flight is now stale
        #if os(iOS)
        backgroundHold.end()
        #endif
        workspace?.projects.disconnected()
        workspace?.unread.disconnected()
        verificationGeneration += 1
        verification?.cancel()
        verification = nil
        isReplacingSocket = false
        endPause()
        versionTask?.cancel()
        versionTask = nil
        endStartingWatch()
        pumpTask?.cancel()
        pollTask?.cancel()
        reconnectTask?.cancel()
        connectTask?.cancel()
        connectTask = nil
        pumpTask = nil
        pollTask = nil
        photoTasks.values.forEach { $0.cancel() }
        photoTasks = [:]
        photoBook.reset() // refetch on reconnect
        elsewhereReads.values.forEach { $0.cancel() }
        elsewhereReads = [:]
        elsewhereRecheck?.cancel()
        elsewhereRecheck = nil
        ownTurnRecoveries.values.forEach { $0.cancel() }
        ownTurnRecoveries = [:]
        ownTurns = []
        elsewhereTips = [:] // read again on reconnect
        runningElsewhere = [:]
        evictingReleases.values.forEach { $0.task.cancel() }
        evictingReleases = [:]
        if let socket {
            Task { await socket.close() }
            for conversation in allConversations {
                conversation.botChatConnectionLost()
            }
        }
        socket = nil
    }

    func tearDown() {
        isTornDown = true
        credentialGate.invalidate()
        let previousClient = client
        Task { await previousClient.invalidate() }
        #if os(macOS)
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        #endif
        route?.cancel()
        route = nil
        readRecheck.cancel()
        rosterRecheck?.cancel()
        rosterRecheck = nil
        sessionsTick?.cancel()
        sessionsTick = nil
        busyClearing?.cancel()
        busyClearing = nil
        FaceImageCache.stopRefetching(scope: botID.uuidString)
        disconnect()
        resumeConnectedWaiters()
        conversations.values.forEach { $0.cancelAll() }
        chatConversations.values.forEach { $0.cancelAll() }
        chatReads.values.forEach { $0.cancel() }
        chatReads = [:]
        for chat in gatewayChats.values.compactMap(\.value) { chat.botChatConnectionLost() }
        gatewayChats = [:]
    }

    /// The gateway is being removed: its Bot Chats' pages close (`AppModel.removeBot`).
    func closeWebViews() {
        for chat in allConversations {
            chat.inspectorIfLoaded?.closeWebViews()
        }
    }

    /// The app went to the background: stop polling and reconnecting until it's back. On iPhone
    /// and iPad the socket stays open for as long as iOS lets the app run, about 30 s: a quick
    /// trip to another app comes back to it as it was, and what arrives meanwhile (a reply still
    /// streaming, a Bot's message) still comes in. When the time is up it closes cleanly (a pause)
    /// and coming back opens a new one at once; either way coming back proves it
    /// (`didBecomeActive`). The time is always given back a few seconds before iOS would take it
    /// (`BackgroundActivity`): held to its end, a busy phone ran the timers late and got the app
    /// ended.
    func didEnterBackground() {
        isInBackground = true
        workspace?.projects.disconnected()
        workspace?.unread.disconnected()
        pollTask?.cancel()
        pollTask = nil
        // A Mac with its windows closed keeps reconnecting (`isAwayOnPhone`).
        if isAwayOnPhone {
            reconnectTask?.cancel()
            reconnectTask = nil
        }
        #if os(iOS)
        if socket != nil, state.isOnline, !isTornDown {
            backgroundHold.begin("Hermes connection") { [weak self] in self?.backgroundTimeRanOut() }
            let left = UIApplication.shared.backgroundTimeRemaining
            ConnectionLog.logger.notice("bots: keeping the socket open in the background (\(left < 3600 ? "\(Int(left)) s" : "time not known yet", privacy: .public))")
        }
        #endif
    }

    #if os(iOS)
    /// The background time is nearly up: the socket closes while it still can, cleanly, rather
    /// than dying with the app suspended.
    private func backgroundTimeRanOut() {
        guard isInBackground, !isTornDown, socket != nil else { return }
        ConnectionLog.logger.notice("bots: background time is up")
        pause()
    }
    #endif

    /// Back in the foreground but not on screen (another gateway is): the socket comes back, or
    /// is proven, and polling resumes.
    func resume() {
        guard isInBackground, !isTornDown else { return }
        isInBackground = false
        #if os(iOS)
        backgroundHold.end()
        #endif
        if isPaused {
            resumeFromPause()
        } else if let socket {
            verify(socket, heardWithin: 3) // kept through a short absence: proven, then polled
        } else {
            connectIfNeeded()
        }
    }

    /// Back in the foreground: a paused socket comes back at once; one kept through a short
    /// absence is proven before it's trusted.
    func didBecomeActive() {
        guard !isTornDown else { return }
        let wasAway = isInBackground
        isInBackground = false
        #if os(iOS)
        backgroundHold.end()
        #endif
        reconnectAttempts = 0
        if let openBot { markRead(openBot) } // seen now, on every device
        readMayHaveMoved() // and what was read elsewhere meanwhile is read here
        if isPaused {
            resumeFromPause()
            return
        }
        if let socket {
            // Back from the background: heard from just now, or proven (a suspended app's socket can
            // look open and answer nothing). Only coming to the front on the Mac, which happens
            // all the time: heard within the heartbeat's reach is enough, and probing anyway only
            // risked a false "dead" from a busy backend.
            verify(socket, heardWithin: wasAway ? 3 : 12)
        } else {
            retryNow()
        }
    }

    /// Proves the socket before it's trusted again: heard from within `seconds`, or a ping that
    /// comes back. A healthy link answers in a moment; one that hasn't by `replaceAfter` gets a
    /// new socket connecting alongside, and whichever proves itself first is kept, so a dead link
    /// costs about as long as a connect, not the ping's whole timeout. The Bots read as connected
    /// throughout, and requests made meanwhile wait for the outcome (`request`).
    private func verify(_ socket: GatewaySocket, heardWithin seconds: Double) {
        guard verification == nil else { return }
        verificationGeneration += 1
        let generation = verificationGeneration
        verification = Task { [weak self] in
            guard let self else { return }
            let kept = await self.prove(socket, heardWithin: seconds)
            // Over before anything is asked of the socket: `refresh` waits for no verification,
            // least of all this one. A newer verification (or a disconnect) owns the state now.
            guard self.verificationGeneration == generation else { return }
            self.verification = nil
            self.isReplacingSocket = false
            // Proven: what waited goes now, while the roster catches up.
            if kept, self.socket === socket, !self.isTornDown {
                Task { await self.verified(socket) }
            }
        }
    }

    /// Whether the socket heard anything (a frame or a heartbeat answer) within `seconds`: a
    /// quiet turn on one that did still has a live connection to hear its end on (`QuietTurn`).
    func socketHeard(within seconds: Double) async -> Bool {
        guard let socket else { return false }
        return await socket.heard(within: seconds)
    }

    /// The race behind `verify`. True: the socket answered and stays. False: it was replaced (a
    /// new one won, or it's being replaced quietly) or is gone.
    private func prove(_ socket: GatewaySocket, heardWithin seconds: Double) async -> Bool {
        if await socket.heard(within: seconds) { return true }
        enum Outcome { case ping(Bool), slow, replacementEnded }
        let (outcomes, sink) = AsyncStream<Outcome>.makeStream()
        let ping = Task { sink.yield(.ping(await socket.probe(timeout: Self.verifyTimeout, closesOnFailure: false))) }
        let timer = Task {
            try? await Task.sleep(for: Self.replaceAfter)
            if !Task.isCancelled { sink.yield(.slow) }
        }
        defer {
            ping.cancel()
            timer.cancel()
            sink.finish()
        }
        for await outcome in outcomes {
            // Replaced (the new socket won) or gone: nothing left to prove.
            guard self.socket === socket, !isTornDown else { return false }
            switch outcome {
            case .ping(true):
                if isReplacingSocket {
                    // The old link answered after all: the replacement is dropped.
                    connectGeneration += 1
                    connectTask?.cancel()
                    connectTask = nil
                    isReplacingSocket = false
                }
                return true
            case .slow:
                guard !isReplacingSocket else { continue }
                ConnectionLog.logger.notice("bots: no answer yet; connecting a replacement alongside")
                isReplacingSocket = true
                startConnect(quietly: true)
                let attempt = connectTask
                Task {
                    await attempt?.value
                    sink.yield(.replacementEnded)
                }
            case .ping(false):
                // Dead. A replacement already connecting carries on as the new socket's connect.
                ConnectionLog.logger.notice("bots: the socket didn't answer; replacing it")
                isReplacingSocket = false
                replaceSocket()
                return false
            case .replacementEnded:
                // It failed (one that connected took the old socket's place: caught above). The
                // ping still decides, within `verifyTimeout`.
                isReplacingSocket = false
            }
        }
        return false
    }

    /// A socket that won't do: closed quietly and a new one connected, still reading as connected
    /// when the Bots were online (`pause`, `resumeFromPause`), as any reconnect otherwise.
    private func replaceSocket() {
        pause()
        if isPaused {
            resumeFromPause()
        } else if connectTask == nil {
            startConnect()
        }
    }

    /// The socket answered: trusted again, and caught up.
    private func verified(_ socket: GatewaySocket) async {
        await refresh()
        if pollTask == nil, self.socket === socket, !isInBackground {
            startPolling()
            workspace?.projects.connected()
            workspace?.unread.connected()
        }
    }

    /// How long a ping may take before the socket counts as dead: a sleeping cellular radio or a
    /// busy Mac answers in a second or two; a socket the suspension killed never does.
    static let verifyTimeout: Duration = .seconds(5)
    /// No answer by then: a replacement starts connecting alongside.
    static let replaceAfter: Duration = .milliseconds(700)

    #if os(macOS)
    /// The Mac is going to sleep: close the socket cleanly. A sleeping Mac's connections die
    /// without a word, and the socket would look open for the minute it takes to notice.
    func willSleep() {
        guard !isTornDown else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        pause()
    }

    /// Awake again: the socket comes back at once, windows open or not (a Mac in the background
    /// keeps its socket, for notifications).
    func didWake() {
        guard !isTornDown else { return }
        reconnectAttempts = 0
        if isPaused {
            resumeFromPause()
        } else if let socket {
            verify(socket, heardWithin: 0) // opened around the sleep: proven, not assumed
        } else {
            retryNow()
        }
    }
    #endif

    /// New connections for the Bot Mode backend's next requests (`AppModel.recycleConnections`).
    func recycleConnections() async {
        await client.recycleConnections()
    }

    // MARK: - Pausing

    /// Lets the socket go quietly (`isPaused`). The gateway carries on with a running reply; the
    /// new socket picks the chats up where they were (`botChatReconnected`).
    private func pause() {
        guard let socket, !isTornDown else { return }
        ConnectionLog.logger.notice("bots: pausing the socket")
        self.socket = nil // first: its close is no drop (`socketClosed` ignores a socket it doesn't hold)
        // A replacement connecting alongside it is now simply the connect; its failure retries.
        isReplacingSocket = false
        workspace?.projects.disconnected()
        workspace?.unread.disconnected()
        pumpTask?.cancel()
        pumpTask = nil
        pollTask?.cancel()
        pollTask = nil
        photoTasks.values.forEach { $0.cancel() }
        photoTasks = [:]
        if state.isOnline { isPaused = true }
        Task { await socket.close() }
    }

    /// Connects again after a pause, straight away and retrying quickly; the Bots read as connected
    /// meanwhile. Not back within `resumeWindow`: the app says so (`resumeTookTooLong`).
    private func resumeFromPause() {
        guard isPaused, !isTornDown else { return }
        ConnectionLog.logger.notice("bots: resuming after a pause")
        reconnectAttempts = 0
        reconnectTask?.cancel()
        reconnectTask = nil
        if connectTask == nil { startConnect(quietly: true) }
        resumeDeadline?.cancel()
        resumeDeadline = Task { [weak self] in
            try? await Task.sleep(for: Self.resumeWindow)
            guard !Task.isCancelled else { return }
            self?.resumeTookTooLong()
        }
    }

    /// Still no socket a few seconds after coming back: say so. The connect keeps trying.
    private func resumeTookTooLong() {
        guard isPaused, socket == nil, !isTornDown else { return }
        ConnectionLog.logger.notice("bots: no socket yet after coming back")
        endPause()
        droppedAt = .now // "Reconnecting…" for a while yet, not "offline" (`reconnectGrace`)
        if state.isOnline { state = .connecting }
        for conversation in allConversations {
            conversation.botChatConnectionLost()
        }
    }

    /// The pause is over, with a socket or without: what waited for it goes on.
    private func endPause() {
        resumeDeadline?.cancel()
        resumeDeadline = nil
        if isPaused { isPaused = false }
        // Waiters loop on `isConnected`: a spare wake costs nothing.
        resumeConnectedWaiters()
        let waiters = socketWaiters.values
        socketWaiters = [:]
        waiters.forEach { $0.resume() }
    }

    /// Waits (at most `timeout`) for the socket a pause took away, connecting if nothing is: a
    /// request made while the app is still away (a notification's reply) brings it back too.
    private func waitForSocket(timeout: Duration = .seconds(10)) async {
        guard socket == nil, isPaused, !isTornDown else { return }
        if connectTask == nil { startConnect(quietly: true) }
        let id = UUID()
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            self?.socketWaiters.removeValue(forKey: id)?.resume()
        }
        await withCheckedContinuation { continuation in
            socketWaiters[id] = continuation
        }
        timer.cancel()
    }

    /// Waits for as long as it takes the Bots to be connected: a message sent while they're away
    /// waits for them rather than failing. True once connected; false when the roster is torn down
    /// or the caller is cancelled (Stop, Don't Send).
    func untilConnected() async -> Bool {
        while !isConnected {
            guard !isTornDown, !Task.isCancelled else { return false }
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    connectedWaiters[id] = continuation
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.connectedWaiters.removeValue(forKey: id)?.resume() }
            }
        }
        return true
    }

    private func resumeConnectedWaiters() {
        let waiters = connectedWaiters.values
        connectedWaiters = [:]
        waiters.forEach { $0.resume() }
    }

    // MARK: - Socket

    private func startPump(_ socket: GatewaySocket) {
        pumpTask?.cancel()
        pumpTask = Task { [weak self] in
            let messages = await socket.messages()
            for await message in messages {
                guard let self, !Task.isCancelled else { return }
                switch message {
                case .frame(.event(let event)):
                    self.route(event)
                case .frame(.request(let request)):
                    await self.handle(request, on: socket)
                case .frame(.response):
                    break
                case .closed(let error):
                    self.socketClosed(error, socket: socket)
                }
            }
        }
    }

    private func route(_ event: GatewayEvent) {
        // The gateway's change watcher: broadcast to every client, not tagged with a profile.
        if event.type == "projects.changed" {
            workspace?.projects.changeEvent(event.type)
            return
        }
        if event.type == "sessions.changed" {
            sessionsChanged()
            return
        }
        // The Bot Screen's control moved (`display.lease`, to every client).
        if event.type == "display.lease" {
            for conversation in allConversations {
                conversation.inspectorIfLoaded?.screenLeaseChanged(event.payload)
            }
            return
        }
        // A Bot Screen started or stopped outside this app (`display.status`, to every client).
        if event.type == "display.status" {
            for conversation in allConversations {
                conversation.screenStatusChanged()
            }
            return
        }
        // Hey Hermes (`docs/voice.md` §4.6): the gateway heard its wake word.
        if event.type == "wake.detected" {
            if let detection = WakeDetection(payload: event.payload) { HeyHermes.shared.detected(detection) }
            return
        }
        if event.sessionID.isEmpty {
            // Broadcasts (`approval.cancelled`, `session.reclaimed`) name their chat in the payload.
            let runtime = event.payload["session_id"]?.stringValue
            let stored = event.payload["stored_session_id"]?.stringValue
            guard runtime != nil || stored != nil else { return }
            for conversation in allConversations
            where (runtime != nil && conversation.runtimeSessionID == runtime) || (stored != nil && conversation.sessionID == stored) {
                conversation.receive(event)
            }
            return
        }
        for conversation in chats(showing: event.sessionID) {
            conversation.receive(event)
        }
    }

    private func handle(_ request: GatewayServerRequest, on socket: GatewaySocket) async {
        let target = chats(showing: request.sessionID).first
        guard let target else {
            // No chat here shows that session; let a window that does answer it.
            await socket.decline(request.id, code: 4404, message: "This chat isn't open in the Hermes app.")
            return
        }
        if let approval = GatewayTurnDecoder.approval(from: request) {
            target.receive(approval)
        } else if let card = HermesRequest.parse(request) {
            target.receive(card)
        } else if PreviewBridge.requestMethods.contains(request.method) {
            // Hermes reading and using the Inspector (`docs/inspector.md` §2). A chat whose
            // Inspector isn't on screen (or was never made) declines, so the gateway stops
            // waiting at once.
            if let answer = await target.inspectorIfLoaded?.answer(request) {
                await socket.respond(to: request.id, result: answer)
            } else {
                await socket.decline(request.id, code: PreviewBridge.notShownCode, message: "This chat's Inspector isn't on screen in the Hermes app.")
            }
        } else {
            // tour: a desktop-only surface.
            await socket.decline(request.id)
        }
    }

    private func socketClosed(_ error: (any Error)?, socket closed: GatewaySocket) {
        guard socket === closed else { return }
        ConnectionLog.logger.notice("bots: socket closed after \(Int(Date.now.timeIntervalSince(self.connectedAt ?? .now)))s\(self.isInBackground ? " in the background" : "", privacy: .public): \(error.map { Self.describe($0) } ?? "no error", privacy: .public)")
        #if os(iOS)
        if isInBackground, state.isOnline, !isTornDown, !Self.needsThePerson(error ?? GatewaySocket.Failure.notConnected, link: link) {
            // Lost while the app was away: the same as pausing it, and coming back reconnects.
            // Nothing is left to keep the app running for.
            pause()
            backgroundHold.end()
            return
        }
        #endif
        if verification != nil, state.isOnline, !isTornDown, !Self.needsThePerson(error ?? GatewaySocket.Failure.notConnected, link: link) {
            // Closed while being proven: replaced quietly, as a failed proof would be. A replacement
            // already connecting becomes the new socket's connect, and its failure retries like one.
            isReplacingSocket = false
            replaceSocket()
            return
        }
        socket = nil
        droppedAt = .now
        pumpTask?.cancel()
        pollTask?.cancel()
        photoTasks.values.forEach { $0.cancel() }
        photoTasks = [:]
        photoBook.reset()
        for conversation in allConversations {
            conversation.botChatConnectionLost()
        }
        guard !isTornDown else { return }
        workspace?.checkConnectionNow()
        // A rejected sign-in needs the person, not a retry loop: stop until something changes. An
        // Automatic link reconnects once, since its token may have rotated, and a refusal of the
        // token read again stops it there (`connect`).
        if (error as? GatewaySocket.Failure)?.closeKind == .signInRefused, link.signIn != .automatic {
            stopTrying(.refused)
            return
        }
        if let refusal = error as? HermesError, refusal.waitsForAccess {
            waitForAccess(refusal)
            return
        }
        state = .connecting
        // Back off unless the connection had been healthy for a while.
        if let connectedAt, Date.now.timeIntervalSince(connectedAt) > 30 { reconnectAttempts = 0 }
        scheduleReconnect()
    }

    /// One JSON-RPC call on the shared socket.
    func request(_ method: String, _ params: [String: JSONValue] = [:], timeout: Duration = .seconds(60)) async throws -> JSONValue {
        try await liveSocket().request(method, params, timeout: timeout)
    }

    /// One call shaped for the socket carrying it (`SessionWire`): `build` gets whether its gateway
    /// has the session authority, read from that socket, since a reconnect may reach another Hermes.
    func request(timeout: Duration = .seconds(60), _ build: (_ sessionAuthority: Bool) -> SessionCall) async throws -> JSONValue {
        let socket = try await liveSocket()
        let call = build(await socket.sessionAuthority)
        return try await socket.request(call.method, call.params, timeout: timeout)
    }

    /// One message's `prompt.submit`, with the params the socket carrying it takes
    /// (`PromptSubmitContract`): read from that socket, since a reconnect may reach another Hermes.
    func submitPrompt(_ submit: PromptSubmitContract, timeout: Duration = .seconds(60)) async throws -> JSONValue {
        let socket = try await liveSocket()
        return try await socket.request("prompt.submit", submit.params(sessionAuthority: await socket.sessionAuthority), timeout: timeout)
    }

    func allowsPromptPhotos(_ count: Int) async throws -> Bool {
        if count <= PromptSubmitContract.authorityPhotoLimit { return true }
        let socket = try await liveSocket()
        return PromptSubmitContract.allowsPhotoCount(count, sessionAuthority: await socket.sessionAuthority)
    }

    /// Stops a Bot Chat's running turn and says how Hermes took it (`BotStopOutcome`). `generation`
    /// names the turn's execution, asked only of the session authority; it throws
    /// `CancellationError` when the turn ended before it was named, and so does this.
    /// `validateBeforeSend` is rechecked before/after socket acquisition (on both authority and
    /// legacy sockets), after `generation`, and immediately before writing so a deferred voice
    /// Cancel whose turn already ended never interrupts a subsequent turn.
    func interruptPrompt(sessionID: String, profile: String?,
                         validateBeforeSend: () -> Bool = { true },
                         generation: () async throws -> Int?) async throws -> BotStopOutcome {
        var authority = false
        do {
            authority = try await LiveInterruptDispatcher.dispatch(
                acquireSocket: { try await self.liveSocket() },
                sessionAuthority: { socket in
                    let isAuthority = await socket.sessionAuthority
                    authority = isAuthority
                    return isAuthority
                },
                generation: generation,
                validateBeforeSend: validateBeforeSend,
                send: { socket, target in
                    try await socket.interrupt(sessionID: sessionID, profile: profile, generation: target)
                }
            )
            return BotStopOutcome(authority: authority, error: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let failure = GatewaySocket.failureLogFields(error)
            ConnectionLog.logger.notice("chat: a stop wasn't taken (\(failure.domain, privacy: .public) \(failure.code, privacy: .public))")
            return BotStopOutcome(authority: authority, error: error)
        }
    }

    /// Steers or redirects a Bot Chat's running turn (`method`: `session.steer` or
    /// `session.redirect`, `SessionWire.correction`). `generation` names the turn's execution,
    /// asked only of the session authority; it throws when the turn can't be named, and so does this.
    /// `validateBeforeSend` is rechecked before/after socket acquisition, after `generation`, and
    /// immediately before writing so a cancelled or superseded redirect never emits a stale frame.
    func correct(_ method: String, sessionID: String, profile: String?, text: String,
                 aside: VoiceAside? = nil,
                 validateBeforeSend: () -> Bool = { true },
                 generation: () async throws -> Int?) async throws -> JSONValue {
        try await LiveRedirectDispatcher.dispatch(
            acquireSocket: { try await self.liveSocket() },
            sessionAuthority: { await $0.sessionAuthority },
            generation: generation,
            validateBeforeSend: validateBeforeSend,
            buildParams: { gen, authority in
                var params = try SessionWire.correction(sessionID: sessionID, text: text, profile: profile,
                                                        generation: gen, sessionAuthority: authority)
                if let aside { params = VoiceTurn.correctionParams(params, aside: aside) }
                return params
            },
            send: { socket, params in
                try await socket.request(method, params)
            }
        )
    }

    /// Changes to a stored chat (branch, rewind, move, compact) when the socket's gateway has the
    /// session authority, which takes them only as `session.mutate`; nil for an older gateway, which
    /// keeps its one-call methods (`SessionMutation`). `timeout` bounds each call: compacting
    /// summarizes the chat with a model first, so it waits longer.
    func sessionMutation(profile: String?, timeout: Duration = .seconds(60)) async throws -> SessionMutation? {
        guard try await sessionAuthority() else { return nil }
        return SessionMutation(profile: profile) { [weak self] method, params in
            guard let self else { throw GatewaySocket.Failure.notConnected }
            return try await self.request(method, params, timeout: timeout)
        }
    }

    /// Whether the socket's gateway has the session authority, read from the socket carrying the
    /// next call, since a reconnect may reach another Hermes.
    func sessionAuthority() async throws -> Bool {
        await (try liveSocket()).sessionAuthority
    }

    /// The shared socket, once it can carry a request.
    private func liveSocket() async throws -> GatewaySocket {
        #if os(iOS)
        // Asked while the app is away (a notification's action): the socket may have died with
        // the app suspended. Proven first, rather than waiting out a request on a dead one.
        if isInBackground, verification == nil, let socket, !(await socket.heard(within: 10)), self.socket === socket {
            verify(socket, heardWithin: 0)
        }
        #endif
        if let verification { await verification.value }
        if socket == nil, isPaused { await waitForSocket() }
        guard let socket else { throw GatewaySocket.Failure.notConnected }
        return socket
    }

    /// Answers Hermes's request `requestID` on the socket, waiting for one coming back from a
    /// pause as `request` does. False when there's none to send it on: the chat keeps the answer
    /// for the next attach (`AnswerLedger`).
    @discardableResult
    func respond(to requestID: String, result: JSONValue) async -> Bool {
        if let verification { await verification.value }
        if socket == nil, isPaused { await waitForSocket() }
        guard let socket else { return false }
        return await socket.respond(to: requestID, result: result)
    }

    /// A repo's checkouts on the gateway (the dashboard's git REST; the protocol has no git calls).
    func gitWorktrees(repo: String) async throws -> [GitWorktree] {
        try await client.gitWorktrees(repo: repo)
    }

    /// A new worktree on a new branch, for a chat that keeps its edits off the main checkout.
    func startProviderSignIn(provider: String, profile: String?) async throws -> (sessionID: String, url: URL, userCode: String, interval: Int, expiresIn: Int?) {
        try await client.startProviderSignIn(provider: provider, profile: profile)
    }

    func pollProviderSignIn(provider: String, sessionID: String, profile: String?) async throws -> String {
        try await client.pollProviderSignIn(provider: provider, sessionID: sessionID, profile: profile)
    }

    /// `hermes gateway restart` (the app's plugins, `docs/plugins.md` §2).
    func restartGateway() async throws {
        try await client.restartGateway()
    }

    /// A secret for the gateway's `.env` (plugin settings of `type: secret`). Write-only.
    func setEnv(key: String, value: String, profile: String?) async throws {
        try await client.setEnv(key: key, value: value, profile: profile)
    }

    /// A task's runs (`GET /api/cron/jobs/{id}/runs`).
    func cronRuns(jobID: String, profile: String?, limit: Int = 20) async throws -> [CronRun] {
        try await client.cronRuns(jobID: jobID, profile: profile, limit: limit)
    }

    /// Full-text chat search (`GET /api/sessions/search`).
    func searchSessions(_ query: String, limit: Int, profile: String?, sources: [String], excludeSources: [String]) async throws -> [SessionSearchResult] {
        try await client.searchSessions(query, limit: limit, profile: profile, sources: sources, excludeSources: excludeSources)
    }

    /// `checkpoints.enabled` in the profile's config (Turn On Checkpoints).
    func setCheckpointsEnabled(_ enabled: Bool, profile: String?) async throws {
        try await client.setCheckpointsEnabled(enabled, profile: profile)
    }

    // MARK: Board (`docs/board.md`; card text is never logged)

    /// The backend the Board calls (`/api/plugins/kanban/…`). It changes when the link does, so
    /// read it for each call.
    var boardClient: BackendClient { client }

    // MARK: Memory (`docs/memory.md`; entries are never kept here)

    func memoryEntries(profile: String?) async throws -> MemoryList {
        try await client.memoryEntries(profile: profile)
    }

    func memoryEntryText(id: String, profile: String?) async throws -> String {
        try await client.memoryEntryText(id: id, profile: profile)
    }

    func editMemoryEntry(id: String, content: String, profile: String?) async throws {
        try await client.editMemoryEntry(id: id, content: content, profile: profile)
    }

    func forgetMemoryEntry(id: String, profile: String?) async throws {
        try await client.forgetMemoryEntry(id: id, profile: profile)
    }

    func memoryStatus(profile: String?) async throws -> MemoryStatus {
        try await client.memoryStatus(profile: profile)
    }

    func memorySettings(profile: String?) async throws -> MemorySettings {
        try await client.memorySettings(profile: profile)
    }

    func setMemorySetting(_ key: String, to value: Bool, profile: String?) async throws {
        try await client.setMemorySetting(key, to: value, profile: profile)
    }

    func setMemoryProvider(_ provider: String, profile: String?) async throws {
        try await client.setMemoryProvider(provider, profile: profile)
    }

    func resetMemory(target: String, profile: String?) async throws {
        try await client.resetMemory(target: target, profile: profile)
    }

    func addGitWorktree(repo: String) async throws -> GitWorktree {
        try await client.addGitWorktree(repo: repo)
    }

    func transcript(storedSessionID: String, profile: String, limit: Int = SessionTranscript.firstPage, offset: Int = 0, toolPreviewChars: Int? = nil) async throws -> SessionTranscript {
        try await client.transcript(storedSessionID: storedSessionID, profile: profile, limit: limit, offset: offset, toolPreviewChars: toolPreviewChars)
    }

    /// HTTP reads need the dashboard's session token, which connecting fetches: an app woken in the
    /// background before it ever connected fetches it now (automatic sign-in only).
    func readyForHTTP() async {
        guard link.signIn == .automatic, await client.credential == nil else { return }
        _ = try? await client.discoverSessionToken()
    }

    // MARK: - Polling

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var quietPolls = 0
            while !Task.isCancelled {
                // Desktop's 5 s while things move, 10 s once the roster has sat still for
                // half a minute, 30 s after five quiet minutes, 15 s in Low Power Mode.
                #if os(macOS)
                // A Mac app behind other windows: coming to the front refreshes at once anyway.
                let inBack = !NSApp.isActive
                #else
                let inBack = false
                #endif
                let interval: Double = PowerState.shared.isLowPower ? 15 : (inBack || quietPolls >= 30 ? 30 : quietPolls >= 6 ? 10 : 5)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled, let self else { return }
                let before = self.profiles
                await self.refresh()
                quietPolls = self.profiles == before ? quietPolls + 1 : 0
            }
        }
    }

    /// `sessions.changed` comes up to every 2 s while anything runs anywhere (a streaming turn moves
    /// its session row), and five things here follow it, each with its own request to a dashboard
    /// that is often the busy process on its machine. One tick serves them all: a quarter second
    /// after the first change, then at most every 3 s while changes keep coming (every 30 s while
    /// the Mac app is behind other apps).
    private func sessionsChanged() {
        guard sessionsTick == nil else { return }
        let spacing: Double = AppPresence.isInBack ? 30 : 3
        let wait = max(0.25, spacing - Date.now.timeIntervalSince(sessionsTickedAt))
        sessionsTick = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.sessionsTick = nil
            self.sessionsTickedAt = .now
            // Project lanes and running chats, read marks (another device may have just read a Bot
            // or a chat), the roster (a Bot may have written where nothing streamed here), and the
            // chat list's live lines.
            self.workspace?.projects.changeEvent("sessions.changed")
            self.readMayHaveMoved()
            self.rosterMayHaveMoved()
            self.workspace?.unread.sessionsMayHaveMoved()
            self.workspace?.activity.sessionsChanged()
            // A chat that appeared anywhere is the app's too (`docs/widgets.md` §11).
            self.workspace?.widgets.markKnownChats()
        }
    }

    /// Hermes' sessions moved (`sessions.changed`): a Bot may have written where no turn streamed
    /// here (a routine's result, another Bot's message, a turn on another device). The roster is
    /// read again at once, then at most every 3 s while changes keep coming (Desktop's pace while
    /// things move), so an open Bot Chat shows it in seconds, not at the next poll (up to 30 s).
    private func rosterMayHaveMoved() {
        guard rosterRecheck == nil, socket != nil, !isInBackground else { return }
        let wait = max(0, 3 - Date.now.timeIntervalSince(rosterRecheckedAt))
        rosterRecheck = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            guard let self, !Task.isCancelled else { return }
            self.rosterRecheck = nil
            self.rosterRecheckedAt = .now
            await self.refresh()
        }
    }

    /// Reads the roster (`profiles.list`), the way Desktop polls it every five seconds.
    func refresh() async {
        guard socket != nil else { return }
        let ticket = busySignal.began()
        // Every way out ends the ticket; once answered, ending it again does nothing.
        defer { updateBusy { $0.ended(ticket) } }
        do {
            let result = try await request("profiles.list", [:], timeout: .seconds(30))
            // A read back slowly is the busy Mac itself (unless the person's own turn explains
            // it); back quickly, busy may clear. Only an open socket's answer counts.
            if socket != nil { updateBusy { $0.answered(ticket) } }
            guard case .array(let rows)? = result["profiles"] else { return }
            apply(rows.map(BotProfile.init(json:)).filter { !$0.name.isEmpty })
            LaunchTrace.mark("Bots fetched (\(rows.count))", id: "Bots fetched")
            if rows != cachedRows {
                cachedRows = rows
                RosterCache.save(botID, rows: rows)
            }
            if refreshProblem != nil { refreshProblem = nil }
            await groupRooms.refresh()
        } catch is CancellationError {
        } catch {
            // A roster read that timed out on an open socket is a busy backend: the polls ask
            // again, and nothing on screen calls the Bots offline meanwhile.
            if BackendClient.isSlowAnswer(error), socket != nil {
                updateBusy { $0.timedOut(ticket) }
                if isBusy, busySince == nil { busySince = .now }
            } else if !hasLoaded {
                state = .failed(Problem.of(error, in: problemContext))
            } else if (error as? GatewaySocket.Failure)?.closeKind != .signInRefused {
                // A socket closed for its sign-in reconnects or stops (`socketClosed`), and that
                // says whether a sign-in is needed: an Automatic link's token may only have changed.
                refreshProblem = Problem.of(error, in: problemContext)
            }
        }
    }

    /// Bot Chats that moved since they were last read, among those active in the last 20 minutes,
    /// have their last rows read for a turn running elsewhere (`ElsewhereTurn`); the Bots found
    /// running are read again every 30 s, so a turn that went quiet stops showing.
    private func readElsewhere(_ bots: [BotProfile], now: Date) {
        var names: Set<String> = []
        for bot in bots {
            names.insert(bot.name)
            guard let chat = bot.canonicalSession,
                  let active = chat.lastActive ?? bot.lastActive,
                  now.timeIntervalSince(active) < TranscriptBuilder.midTurnStaleAfter else {
                elsewhereTips[bot.name] = nil
                if runningElsewhere[bot.name] != nil { runningElsewhere[bot.name] = nil }
                continue
            }
            let tip = "\(chat.resolvedID)|\(chat.messageCount ?? -1)|\(active.timeIntervalSince1970)"
            guard elsewhereTips[bot.name] != tip else { continue }
            elsewhereTips[bot.name] = tip
            readElsewhere(bot.name, chat: chat.resolvedID)
        }
        for name in runningElsewhere.keys where !names.contains(name) { runningElsewhere[name] = nil }
        for name in ownTurns where ownTurnRecoveries[name] == nil && elsewhereReads[name] == nil {
            guard let chat = bot(named: name)?.canonicalSession?.resolvedID else {
                ownTurns.remove(name)
                continue
            }
            readElsewhere(name, chat: chat)
        }
    }

    private func readElsewhere(_ name: String, chat: String) {
        elsewhereReads[name]?.cancel()
        elsewhereReads[name] = Task { [weak self, client] in
            let tail = try? await client.transcript(storedSessionID: chat, profile: name, limit: 12)
            guard let self, !Task.isCancelled, let tail else { return }
            self.elsewhereReads[name] = nil
            // A turn this app streams is live, not elsewhere.
            let working = self.conversations[name]?.isWorking == true
            let settledAt = self.keptStop(name)
            let turn = working ? nil : self.turnBook.shown(name, rows: tail.messages, settledAt: settledAt)
            if self.runningElsewhere[name] != turn { self.runningElsewhere[name] = turn }
            // The person's own turn stopping mid-work runs on the gateway, which says whether it still
            // does: it isn't left showing as working for 20 minutes once it died (a gateway restart).
            // One the app lost track of is looked at again on every read, though nothing shows it.
            if !working, BotTurnBook.needsLook(tail.messages, settledAt: settledAt) {
                self.ownTurns.insert(name)
                self.recoverOwnTurn(name, chat: chat, from: tail.messages)
            } else {
                self.ownTurns.remove(name)
                self.turnBook.found(name)
            }
            self.recheckElsewhere()
        }
    }

    /// A Bot's own turn whose stored rows stop mid-work, with no chat here following it live: the
    /// roster finds out how it ended the way the chat does (`TurnRecovery`, `docs/chat.md` §2). It
    /// asks whether Hermes runs the chat and reads its last rows again, and keeps showing the Bot
    /// working meanwhile. Still running, it shows working (the next roster read looks again); stored
    /// whole, the rows take over; two looks a second apart finding nothing running and the rows
    /// partway (`TurnRecovery.forBotsList`), it ended there and stops showing as working. With no
    /// answer within the minute it stops showing as working too, but isn't "Stopped": the app lost
    /// track of it (`BotTurnBook.lose`), and the next roster read looks again.
    private func recoverOwnTurn(_ name: String, chat: String, from tail: [SessionMessage]) {
        guard ownTurnRecoveries[name] == nil else { return }
        ownTurnRecoveries[name] = Task { [weak self] in
            let began = Date.now
            var recovery = TurnRecovery.forBotsList()
            var step = TurnRecovery.Step.wait(0)
            // The rows last read: where the turn ended, should no look read them again.
            var stored = tail
            while case .wait(let seconds) = step {
                if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
                guard let self, !Task.isCancelled else { return }
                // The chat runs the turn here now, or already settled it: it's the one to follow.
                guard self.conversations[name]?.isWorking != true else { break }
                let look = await self.lookAtOwnTurn(name, chat: chat, within: TurnRecovery.timeout(elapsed: Date.now.timeIntervalSince(began)))
                guard !Task.isCancelled else { return }
                if let rows = look.stored { stored = rows }
                if self.keptStop(name) == TranscriptBuilder.lastTurnRowID(stored) { break }
                step = recovery.next(after: look.look, elapsed: Date.now.timeIntervalSince(began))
            }
            guard let self, !Task.isCancelled else { return }
            self.ownTurnRecoveries[name] = nil
            switch step {
            case .settle:
                self.settleOwnTurn(name, rows: stored)
            case .lost:
                self.loseOwnTurn(name, rows: stored)
            case .follow, .handOver:
                // It runs, or its rows say what it is now.
                self.turnBook.found(name)
                guard self.conversations[name]?.isWorking != true else { return }
                let turn = self.turnBook.shown(name, rows: stored, settledAt: self.keptStop(name))
                if self.runningElsewhere[name] != turn { self.runningElsewhere[name] = turn }
            case .wait:
                break
            }
        }
    }

    /// What one of `lookAtOwnTurn`'s reads answered.
    nonisolated private enum OwnTurnRead: Sendable {
        case running(Bool?)
        case stored([SessionMessage]?)
        case timedOut
    }

    /// One look for `recoverOwnTurn`: whether Hermes runs the chat now (a turn waiting on the person
    /// runs too) and its last rows, both given up after `limit` seconds.
    private func lookAtOwnTurn(_ name: String, chat: String, within limit: TimeInterval) async -> (look: TurnRecovery.Look, stored: [SessionMessage]?) {
        let client = client
        var running: Bool?
        var stored: [SessionMessage]?
        await withTaskGroup(of: OwnTurnRead.self) { group in
            group.addTask { .stored(try? await client.transcript(storedSessionID: chat, profile: name, limit: 12).messages) }
            group.addTask { .running(await self.gatewayHoldsTurn(in: chat, within: limit)) }
            group.addTask {
                try? await Task.sleep(for: .seconds(limit))
                return .timedOut
            }
            var answered = 0
            for await read in group {
                switch read {
                case .running(let value): running = value
                case .stored(let value): stored = value
                case .timedOut: break
                }
                answered += 1
                if case .timedOut = read { break }
                if answered == 2 { break }
            }
            group.cancelAll()
        }
        return (TurnRecovery.look(running: running, stored: stored), stored)
    }

    /// Whether Hermes has a turn under way in the stored chat `chat` (`session.active_list`), nil when
    /// it couldn't be asked within `limit` seconds. Asked afresh on the socket, not through the lists'
    /// shared answer: that one waits as long as a frozen backend holds it, and is up to 2 s old.
    /// Hermes lists the sessions of its own process (`tui_gateway`, where Bot Chats run): a turn in
    /// another Hermes process, a terminal's `--resume`, reads as not running, as it does for the
    /// chat's attach (`session.resume`'s `running`).
    private func gatewayHoldsTurn(in chat: String, within limit: TimeInterval) async -> Bool? {
        guard isConnected else { return nil }
        let client = ProjectsClient(profile: nil) { [weak self] method, params in
            guard let self else { throw CancellationError() }
            return try await self.request(method, params, timeout: .seconds(limit))
        }
        guard let rows = try? await client.activeSessions() else { return nil }
        return rows.contains { $0.sessionKey == chat && $0.holdsTurn }
    }

    /// The roster settled a Bot's own turn where its rows stop: the Bot stops showing as working, and
    /// its chat, when it's open, shows the turn ended there.
    private func settleOwnTurn(_ name: String, rows: [SessionMessage]) {
        guard let row = BotTurnBook.stoppedRow(rows) else { return }
        // The chat's own record, through the chat when it's loaded so its copy stays the same.
        if let conversation = conversations[name] {
            conversation.turnSettledByRoster(at: row)
        } else {
            var kept = keptTurns.turn(for: keptKey(name))
            kept.stoppedAt = row
            keptTurns.set(kept, for: keptKey(name))
        }
        turnBook.found(name)
        ownTurns.remove(name)
        if runningElsewhere[name] != nil { runningElsewhere[name] = nil }
        workspace?.activity.botTurnSettled(name)
    }

    /// The Bot Chat's key in `KeptTurns`, as the chat's own (`ConversationModel.cacheKey`).
    private func keptKey(_ name: String) -> String {
        "bot-\(botID.uuidString)-\(name)"
    }

    /// The row the Bot Chat's last turn settled at, kept on the device (`KeptTurn.stoppedAt`).
    private func keptStop(_ name: String) -> Int? {
        keptTurns.turn(for: keptKey(name)).stoppedAt
    }

    /// The roster couldn't find out how a Bot's own turn ended: it stops showing as working, its chat
    /// doesn't say "Stopped", and the next roster read looks again (`ownTurns` keeps it).
    private func loseOwnTurn(_ name: String, rows: [SessionMessage]) {
        guard turnBook.lose(name, rows: rows) else { return }
        if runningElsewhere[name] != nil { runningElsewhere[name] = nil }
        workspace?.activity.botTurnSettled(name)
    }

    /// The Bot's chat settled its last turn (finished, or stopped where Hermes stored it, which it
    /// keeps in its `KeptTurn`): the row, tile, face and working lines stop showing it as working at
    /// once, and the roster's own look at it ends.
    func chatSettledTurn(_ name: String) {
        turnBook.found(name)
        ownTurnRecoveries.removeValue(forKey: name)?.cancel()
        workspace?.activity.botTurnSettled(name)
        guard runningElsewhere[name] != nil else { return }
        runningElsewhere[name] = nil
        // A turn going on after the row the chat settled at shows again from the rows themselves.
        if let chat = bot(named: name)?.canonicalSession?.resolvedID { readElsewhere(name, chat: chat) }
    }

    /// The Bot's chat lost track of its last turn (no answer within the recovery's minute): the Bot
    /// stops showing it as working, but it isn't settled there, so the roster's reads keep asking.
    func chatLostTurn(_ name: String, rows: [SessionMessage]) {
        turnBook.lose(name, rows: rows)
        workspace?.activity.botTurnSettled(name)
        if runningElsewhere[name] != nil { runningElsewhere[name] = nil }
    }


    private func recheckElsewhere() {
        guard elsewhereRecheck == nil, !runningElsewhere.isEmpty else { return }
        elsewhereRecheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled else { return }
            self.elsewhereRecheck = nil
            for name in self.runningElsewhere.keys {
                guard let chat = self.bot(named: name)?.canonicalSession?.resolvedID else { continue }
                self.readElsewhere(name, chat: chat)
            }
        }
    }

    /// - Parameter fromGateway: false for a change made here (`saveFlag`) or the device's copy
    ///   (`restoreCachedRoster`): the list is rebuilt, but nothing that only a read the gateway
    ///   answered can say (the list is the gateway's, it's not busy, it's online) moves.
    private func apply(_ fresh: [BotProfile], fromGateway: Bool = true) {
        var fresh = fresh
        // Pins and hides still on their way (`saveFlag`): a roster read from before them doesn't
        // move the Bot back.
        if !pendingFlags.isEmpty {
            for index in fresh.indices {
                for (key, pending) in pendingFlags[fresh[index].name] ?? [:] {
                    fresh[index].meta.raw[key] = pending.value == .null ? nil : pending.value
                }
            }
        }
        let previous = index
        if fresh != profiles {
            profiles = fresh
            index = Dictionary(fresh.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            reorder()
        }
        guard fromGateway else { return }
        if !load.hasLiveList { load.gatewayAnswered() }
        // A failed first read must not leave a working socket looking offline.
        if socket != nil, !state.isOnline { state = .online(version: version) }
        // Time windows move even when the roster doesn't.
        let now = Date.now
        let active = Set(fresh.filter { $0.isActive(now: now) }.map(\.name))
        let working = Set(fresh.filter { bot in
            bot.workerSession?.lastActive.map { now.timeIntervalSince($0) < 150 } ?? false
        }.map(\.name))
        if active != activeNames { activeNames = active }
        if working != workingNames { workingNames = working }
        readElsewhere(fresh, now: now)
        readOtherChats(fresh)
        updateUnread()
        // A Bot whose chat moved on has its row's last line read again (`LastLineBook`).
        workspace?.unread.readStaleLines()
        loadPhotos()
        for bot in fresh {
            guard let conversation = conversations[bot.name] else { continue }
            conversation.botRosterChanged(bot, previous: previous[bot.name])
        }
    }

    // MARK: - Unread

    // MARK: - A Bot's other chats

    /// Reads the chats of each Bot whose sessions moved since they were last read
    /// (`docs/bots-groups-skills.md` §1.2b): one `GET /api/profiles/sessions?profile=<bot>` each.
    private func readOtherChats(_ bots: [BotProfile]) {
        guard chatsSupport != .unsupported else { return }
        let names = Set(bots.map(\.name))
        for name in Array(otherChats.keys) where !names.contains(name) { otherChats[name] = nil }
        for bot in bots {
            let last = bot.lastSession
            let tip = "\(last?.id ?? "")|\(last?.lastActive?.timeIntervalSince1970 ?? 0)|\(last?.messageCount ?? -1)|\(bot.canonicalSession?.id ?? "")"
            guard chatTips[bot.name] != tip else { continue }
            chatTips[bot.name] = tip
            readOtherChats(of: bot.name)
        }
    }

    /// Some Bot's chats are being read, as they are right after the Bots come in: a notification
    /// tap with no gateway to ask waits for them (`NoticeReadiness.botChatsRead`).
    var isReadingOtherChats: Bool { !chatReads.isEmpty }

    /// Reads one Bot's chats now. An older Hermes answers 404 for the route: no chats line, and
    /// New Chat says what to update.
    func readOtherChats(of name: String) {
        guard chatReads[name] == nil else { return }
        chatReads[name] = Task { [weak self] in
            guard let self else { return }
            defer { self.chatReads[name] = nil }
            let canonical = Set([self.bot(named: name)?.canonicalSession?.id, self.bot(named: name)?.canonicalSession?.resolvedID].compactMap { $0 })
            do {
                guard let chats = try await self.client.botChats(profile: name, excluding: canonical) else {
                    self.chatsSupport = .unsupported
                    self.otherChats = [:]
                    return
                }
                guard !Task.isCancelled else { return }
                if self.chatsSupport != .supported { self.chatsSupport = .supported }
                self.adoptOtherChats(chats, of: name)
            } catch {
                // The list stays as it was; the next move reads it again.
                self.chatTips[name] = nil
            }
        }
    }

    private func adoptOtherChats(_ fresh: [BotOtherChat], of name: String) {
        var chats = fresh
        // A chat made here that Hermes doesn't list yet (no message stored) stays until it does.
        for kept in otherChats[name] ?? [] where !chats.contains(where: { $0.id == kept.id }) {
            let key = BotChats.key(name, chatID: kept.id)
            if chatConversations[key]?.isEmpty == false || chatConversations[key]?.isWorking == true { chats.append(kept) }
        }
        chats = BotChats.ordered(chats)
        // Written once at the end: each write tells the Bot's box.
        var marks = chatReadMarks
        for chat in chats {
            let key = BotChats.key(name, chatID: chat.id)
            // Seeded on first sight: a chat that was already there isn't news.
            if marks[key] == nil { marks[key] = chat.time ?? .now }
            if key == openChatKey, Self.isInFront { marks[key] = max(marks[key] ?? .distantPast, chat.time ?? .now) }
            // Moved elsewhere while it sat idle here: its transcript is read again.
            if let conversation = chatConversations[key], conversation.loadState == .loaded, !conversation.isWorking,
               let old = otherChats[name]?.first(where: { $0.id == chat.id }), old.messageCount != chat.messageCount {
                conversation.reload()
            }
        }
        if marks != chatReadMarks { chatReadMarks = marks }
        saveChatReadMarks()
        if otherChats[name] != chats { otherChats[name] = chats }
    }

    /// A chat's turn ended, or one was made here: its Bot's list is read again.
    func otherChatsMayHaveMoved(_ name: String) {
        chatTips[name] = nil
        readOtherChats(of: name)
    }

    /// The conversation of one of a Bot's other chats (`chatID`), or a new chat (`nil`). A new chat
    /// left empty is opened again rather than a second one made.
    func chatConversation(_ name: String, chatID: String?) -> ConversationModel {
        let key = BotChats.key(name, chatID: chatID)
        if let existing = chatConversations[key] {
            if chatRecent.last != key { chatRecent = ConversationCacheEviction.touching(key, in: chatRecent) }
            return existing
        }
        let conversation = ConversationModel(roster: self, botName: name, chatID: chatID, workspace: workspace)
        chatConversations[key] = conversation
        keepRecentChats(key)
        return conversation
    }

    /// Opening another chat lets the least recently opened ones go past a dozen, as the chat list's
    /// chats do (`docs/chat.md` §3c.5): never the one opened or shown, nor one with something
    /// under way or a pending `session.resume` (`ConversationModel.canEvictFromCache`). One that
    /// goes loads again when opened.
    private func keepRecentChats(_ key: String) {
        chatRecent = ConversationCacheEviction.touching(key, in: chatRecent.filter { chatConversations[$0] != nil })
        evictExcessChats(pinning: key)
    }

    /// Rechecks capacity once a pending `session.resume` finishes and applies its running/queued/
    /// open-request state, so an idle chat that stayed protected during attach is evicted promptly.
    func recheckChatCacheCapacity() {
        evictExcessChats()
    }

    private func evictExcessChats(pinning extraPinned: String? = nil) {
        chatRecent = chatRecent.filter { chatConversations[$0] != nil }
        var pinned: Set<String> = []
        if let extraPinned { pinned.insert(extraPinned) }
        if let openChatKey { pinned.insert(openChatKey) }
        let victims = ConversationCacheEviction.victims(
            order: chatRecent, capacity: ConversationCacheEviction.defaultCapacity, pinned: pinned
        ) { chatConversations[$0]?.canEvictFromCache == true }
        guard !victims.isEmpty else { return }
        for victim in victims {
            if let conversation = chatConversations.removeValue(forKey: victim) {
                evictOtherChat(victim, conversation)
            }
        }
        let gone = Set(victims)
        chatRecent.removeAll { gone.contains($0) }
    }

    /// Waits for any in-flight eviction release of `key` to finish so neither a rapid reopen nor
    /// `session.delete` races the evicted model's detach or close.
    func waitForEvictionRelease(for key: String) async {
        while let entry = evictingReleases[key] {
            let token = entry.id
            await entry.task.value
            if evictingReleases[key]?.id == token { break }
        }
    }

    /// Tears down an evicted idle other chat and releases its gateway attachment without closing
    /// a rapidly reopened session. Models with a pending `session.resume` are never evicted until
    /// their reply has been applied and confirmed idle.
    private func evictOtherChat(_ key: String, _ conversation: ConversationModel) {
        let handoff = conversation.markEvictedForCache()
        guard let runtime = handoff.runtime else { return }
        let prior = evictingReleases[key]?.task
        let token = UUID()
        let task = Task { [weak self] in
            defer {
                if self?.evictingReleases[key]?.id == token {
                    self?.evictingReleases[key] = nil
                }
            }
            if let prior { await prior.value }
            guard let self, !Task.isCancelled, self.isConnected else { return }
            let authority = (try? await self.sessionAuthority()) == true
            let reopened = self.chatConversations[key] != nil
            switch ConversationCacheEviction.releaseAction(
                sessionAuthority: authority, runtime: runtime, subscription: handoff.subscription, reopened: reopened
            ) {
            case .none:
                break
            case .detach(let runtimeID, let subscriptionID):
                _ = try? await self.request(
                    "session.detach",
                    SessionMutation.detachParams(sessionID: runtimeID, subscriptionID: subscriptionID, profile: handoff.profile),
                    timeout: .seconds(10)
                )
            case .close(let runtimeID):
                _ = try? await CheckpointsClient { method, params in
                    try await self.request(method, params, timeout: .seconds(10))
                }.closeSession(sessionID: runtimeID)
            }
        }
        evictingReleases[key] = (token, task)
    }

    /// The other chats' conversations opened this launch: LiveActivity and the rollup read them.
    var loadedChatConversations: [String: ConversationModel] { chatConversations }

    #if DEBUG
    /// Debug-only single-Bot mutation hooks for verifying per-Bot row and tile redraw isolation.
    func debugMutateForProbe(bot name: String, kind: String) {
        switch kind {
        case "photo":
            photos[name] = photos[name] == "probe-avatar-a" ? "probe-avatar-b" : "probe-avatar-a"
        case "chats":
            var list = otherChats[name] ?? []
            if let first = list.first, first.id == "probe-chat" {
                list.removeFirst()
            } else {
                list.insert(BotOtherChat(id: "probe-chat", title: "Probe chat", startedAt: .now, lastActive: .now), at: 0)
            }
            otherChats[name] = list
        case "active":
            if activeNames.contains(name) { activeNames.remove(name) } else { activeNames.insert(name) }
        case "profile":
            if var bot = index[name] {
                bot.profileDescription = bot.profileDescription == "Probe role" ? "Updated role" : "Probe role"
                index[name] = bot
            }
        case "version":
            if state.isOnline {
                state = .online(version: version == "0.23.4-probe" ? "0.23.5-probe" : "0.23.4-probe")
                version = version == "0.23.4-probe" ? "0.23.5-probe" : "0.23.4-probe"
            }
        default:
            break
        }
    }
    #endif

    /// Hermes made the new chat (its first send): it's kept under its id, listed at once as
    /// "New chat", and the selection follows it.
    func otherChatCreated(_ name: String, chat conversation: ConversationModel, id: String) {
        let newKey = BotChats.key(name, chatID: nil)
        let key = BotChats.key(name, chatID: id)
        if chatConversations[newKey] === conversation { chatConversations[newKey] = nil }
        chatConversations[key] = conversation
        chatRecent = ConversationCacheEviction.touching(key, in: chatRecent.filter { $0 != newKey })
        conversation.rekeyOtherChat(key)
        chatReadMarks[key] = .now
        var chats = otherChats[name] ?? []
        if !chats.contains(where: { $0.id == id }) {
            chats.insert(BotOtherChat(id: id, startedAt: .now, lastActive: .now), at: 0)
            otherChats[name] = chats
        }
        if openChatKey == newKey { openChatKey = key }
        workspace?.otherChatCreated(name, id: id)
        otherChatsMayHaveMoved(name)
    }

    /// Whether the chat moved since this device last read it.
    func chatUnread(_ name: String, _ chat: BotOtherChat) -> UnreadBadge {
        let key = BotChats.key(name, chatID: chat.id)
        let slot = botSlot(name)
        if key == slot.openChatKey { return .none }
        guard let mark = slot.readMarks[key], let time = chat.time else { return .none }
        return time > mark.addingTimeInterval(0.5) ? .dot : .none
    }

    func markChatRead(_ key: String) {
        guard let (name, id) = BotChats.parse(key: key).map({ ($0.bot, $0.chatID) }) else { return }
        let time = otherChats[name]?.first { $0.id == id }?.time ?? .now
        chatReadMarks[key] = max(time, .now)
        saveChatReadMarks()
    }

    func markChatsRead(_ name: String) {
        for chat in otherChats[name] ?? [] { markChatRead(BotChats.key(name, chatID: chat.id)) }
    }

    private func saveChatReadMarks() {
        let stored = chatReadMarks.mapValues(\.timeIntervalSince1970)
        UserDefaults.standard.set(stored, forKey: "botChats.read.\(botID.uuidString)")
    }

    /// The device's read marks and folds for this gateway's chats, read once at launch.
    private func restoreChatState() {
        let stored = UserDefaults.standard.dictionary(forKey: "botChats.read.\(botID.uuidString)") as? [String: Double] ?? [:]
        chatReadMarks = stored.mapValues { Date(timeIntervalSince1970: $0) }
        let open = UserDefaults.standard.stringArray(forKey: "botChats.open.\(botID.uuidString)") ?? []
        chatFolds = BotChatFolds(open: Set(open))
    }

    /// Renames another chat through its stored row (`PATCH /api/sessions/{id}`): the session
    /// authority has no `session.title`, and a rename needn't resume the chat.
    func renameChat(_ name: String, id: String, to title: String) async throws {
        try await client.setTitle(title, storedSessionID: id, profile: name)
        if var chats = otherChats[name], let index = chats.firstIndex(where: { $0.id == id }) {
            chats[index].title = title
            otherChats[name] = chats
        }
    }

    /// Archives another chat (`session.archive`): it leaves the list and Hermes keeps it.
    func archiveChat(_ name: String, id: String) async throws {
        _ = try await request("session.archive", ["session_id": .string(id), "archived": .bool(true), "profile": .string(name)])
        dropChat(name, id: id)
    }

    /// Deletes another chat (`session.delete`). Hermes refuses while a session holds it, so this
    /// device lets go of it first (waiting on any in-flight eviction release too); a turn running
    /// anywhere refuses it (4023).
    func deleteChat(_ name: String, id: String) async throws {
        let key = BotChats.key(name, chatID: id)
        await waitForEvictionRelease(for: key)
        if let conversation = chatConversations[key] { await conversation.letGoOfSession() }
        // A pending attach that settled idle during letGoOfSession may have queued an eviction release.
        await waitForEvictionRelease(for: key)
        _ = try await request("session.delete", ["session_id": .string(id), "profile": .string(name)])
        // Its calls go with it (`docs/voice.md` §4.3d); an archived chat keeps them.
        TalkCenter.shared.removeRecords(forSessionIDs: Set([id, key, chatConversations[key]?.sessionID].compactMap(\.self)))
        dropChat(name, id: id)
    }

    private func dropChat(_ name: String, id: String) {
        let key = BotChats.key(name, chatID: id)
        chatConversations.removeValue(forKey: key)?.cancelAll()
        chatRecent.removeAll { $0 == key }
        otherChats[name]?.removeAll { $0.id == id }
        chatReadMarks[key] = nil
        saveChatReadMarks()
        workspace?.otherChatRemoved(name, id: id)
    }

    /// A Bot's chat running here (its conversation's turn) or anywhere (`session.active_list`,
    /// through `LiveActivity`).
    func chatState(_ name: String, _ chat: BotOtherChat) -> BotChatState {
        let key = BotChats.key(name, chatID: chat.id)
        let line = workspace?.activity.state(for: key)
        return BotChatState(
            needsYou: line?.needsYou == true,
            running: chatConversations[key]?.isWorking == true || line?.isLive == true,
            unread: chatUnread(name, chat)
        )
    }

    /// The Bot's row with its chats rolled in (`docs/bots-groups-skills.md` §1.2b).
    func chatsRollup(_ name: String, botChat: BotChatState, botChatTime: Date?) -> BotChatsRollup {
        let chats = chats(of: name).map { ($0, chatState(name, $0)) }
        return BotChatsRollup(botChat: botChat, botChatTime: botChatTime, chats: chats)
    }

    /// Any of the Bot's other chats is running.
    func anyChatRunning(_ name: String) -> Bool {
        chats(of: name).contains { chatState(name, $0).running }
            || chatConversations.contains { BotChats.parse(key: $0.key)?.bot == name && $0.value.isWorking }
    }

    /// A Bot's activity watermark is seeded on first sight; a later advance of its Bot Chat makes it
    /// unread, unless the Bot Chat was read since on another device (`serverRead`). A routine's run
    /// in a session of its own isn't news in the chat, and it's the Bot Chat Hermes' read mark is on.
    private func updateUnread() {
        var marks = watermarks
        var next = unread
        for bot in profiles {
            guard let active = bot.chatActivity?.timeIntervalSince1970 else { continue }
            guard let seen = marks[bot.name] else {
                marks[bot.name] = active
                continue
            }
            // Open or not: what's been on screen decides (the chat marks it read, `markRead`), so
            // news below where the person stopped reading stays unread.
            if active > max(seen, serverRead[bot.name] ?? 0) + 0.5 {
                next.insert(bot.name)
            }
        }
        next.formIntersection(profiles.map(\.name))
        if next != unread { unread = next }
        if marks != watermarks {
            watermarks = marks
            UserDefaults.standard.set(marks, forKey: Self.watermarkKey(botID))
        }
        checkReadElsewhere()
    }

    /// Read now, here and on every device.
    func markRead(_ name: String) {
        if unread.contains(name) { unread.remove(name) }
        if markedUnread.contains(name) {
            markedUnread.remove(name)
            // Shared below once the watermark moves; a mark of 0 needs clearing even when it hasn't.
            serverRead[name] = 0
        }
        guard let bot = bot(named: name), let active = bot.chatActivity?.timeIntervalSince1970 else { return }
        if (watermarks[name] ?? 0) < active {
            watermarks[name] = active
            UserDefaults.standard.set(watermarks, forKey: Self.watermarkKey(botID))
        }
        shareRead(bot)
    }

    /// Tells Hermes the Bot Chat was read (the mark Hermes Desktop keeps), so the person's other
    /// devices stop showing the Bot unread. While the Bot keeps writing on screen, at most every
    /// 10 s (the last one carries what came meanwhile); a mark that doesn't land waits in the read
    /// outbox and goes when the gateway answers (`docs/inbox.md` §4).
    private func shareRead(_ bot: BotProfile) {
        let name = bot.name
        guard let chat = bot.canonicalSession, let active = bot.chatActivity?.timeIntervalSince1970,
              (serverRead[name] ?? 0) + 0.5 < active, !sharingRead.contains(name) else { return }
        let wait = readThrottle.wait(for: name)
        guard wait == 0 else {
            guard trailingRead[name] == nil else { return }
            trailingRead[name] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard let self, !Task.isCancelled else { return }
                self.trailingRead[name] = nil
                // What came since, behind other apps, wasn't seen: only the read already made goes then.
                guard let bot = self.bot(named: name),
                      Self.isInFront || (bot.chatActivity?.timeIntervalSince1970 ?? 0) <= active + 0.5 else { return }
                self.shareRead(bot)
            }
            return
        }
        readThrottle.sent(name)
        sharingRead.insert(name)
        Task { [weak self] in
            guard let self else { return }
            defer { self.sharingRead.remove(name) }
            let key = UnreadStore.botKey(name)
            do {
                try await self.client.markRead(storedSessionID: chat.resolvedID, profile: name)
                // Stamped by the server after this activity; its clock, not ours, so no later.
                self.serverRead[name] = max(self.serverRead[name] ?? 0, active)
                self.workspace?.unread.readSent(key, through: Date(timeIntervalSince1970: active))
                self.workspace?.unread.didRead(chats: self.botChats.filter { $0.value == name }.keys.sorted())
            } catch is CancellationError {
            } catch {
                let failure = error as NSError
                ConnectionLog.logger.notice("bots: couldn't mark \(name, privacy: .public) read (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)); it waits")
                self.workspace?.unread.readFailed(key, through: Date(timeIntervalSince1970: active))
            }
        }
    }

    /// A read waiting in the outbox: sent now unless the Bot wrote since (`ReadOutbox.isCurrent`).
    func resendRead(_ name: String, through: Date) -> Bool {
        guard let bot = bot(named: name), let active = bot.chatActivity else { return false }
        guard active.timeIntervalSince(through) <= 0.5 else { return false }
        shareRead(bot)
        return true
    }

    /// Mark as Unread (`docs/inbox.md` §5): a dot on every device until the Bot Chat is opened.
    func markUnread(_ name: String) async throws {
        guard let chat = bot(named: name)?.canonicalSession else { return }
        markedUnread.insert(name)
        unread.insert(name)
        do {
            try await client.markUnread(storedSessionID: chat.resolvedID, profile: name)
        } catch {
            markedUnread.remove(name)
            unread.remove(name)
            throw error
        }
    }

    /// How far a Bot Chat was read, here or on another device: what its count starts after.
    func readPoint(_ name: String) -> Date? {
        let seconds = max(serverRead[name] ?? 0, watermarks[name] ?? 0)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    /// The person is looking at the app. A Mac often keeps a Bot Chat open all day: that counts as
    /// read here, but only what was on screen while Hermes was in front is read on other devices.
    /// Reading is possible: the app in front, and on the Mac a screen that isn't locked or asleep.
    static var isInFront: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        NSApp.isActive && !ScreenLock.isLocked
        #endif
    }

    /// Hermes' sessions moved (`sessions.changed`, which covers read marks), or the app came to the
    /// front: another device may have just read a Bot that's unread here, or marked one unread.
    private func readMayHaveMoved() {
        readRecheck.mayHaveMoved()
    }

    /// Bots unread here that another device may have read since: ask Hermes for the Bot Chat's
    /// read mark, every 15 s at first, backing off to every 2 minutes while it stays unread, or
    /// `now` when Hermes says something moved. Then (at most every 30 s) the read Bots, which
    /// another device may have marked unread.
    private func checkReadElsewhere(now: Bool = false) {
        readRecheck.keep(unread)
        var names = Array(unread)
        if now, Date.now.timeIntervalSince(readBotsCheckedAt) > 30 {
            readBotsCheckedAt = .now
            names += profiles.map(\.name).filter { !unread.contains($0) && $0 != openBot }
        }
        for name in names {
            guard let chat = index[name]?.canonicalSession, readRecheck.isDue(name, now: now) else { continue }
            Task { [weak self] in
                guard let self else { return }
                defer { self.readRecheck.answered(name) }
                guard let mark = try? await self.client.readMark(storedSessionID: chat.resolvedID, profile: name) else { return }
                self.adopt(mark, for: name)
            }
        }
    }

    /// What Hermes says about a Bot Chat's read mark.
    private func adopt(_ mark: ReadMark, for name: String) {
        switch mark {
        case .markedUnread:
            guard name != openBot, !markedUnread.contains(name) else { return }
            markedUnread.insert(name)
            unread.insert(name)
        case .readUntil(let read):
            let seconds = read.timeIntervalSince1970
            serverRead[name] = max(serverRead[name] ?? 0, seconds)
            if markedUnread.contains(name) { markedUnread.remove(name) }
            guard let active = index[name]?.chatActivity?.timeIntervalSince1970, seconds + 0.5 >= active,
                  unread.contains(name) else { return }
            ConnectionLog.logger.notice("bots: \(name, privacy: .public) was read on another device")
            unread.remove(name)
            if (watermarks[name] ?? 0) < active {
                watermarks[name] = active
                UserDefaults.standard.set(watermarks, forKey: Self.watermarkKey(botID))
            }
        case .untracked:
            break
        }
    }

    // MARK: - Avatars

    /// Fetches picture avatars, once per revision (`FacePhotoBook`). Desktop also stores a 160 px
    /// raster of every drawn face; those are skipped (unless marked as a photo) so the native face
    /// can animate.
    private func loadPhotos() {
        for bot in profiles {
            guard bot.hasAvatar else {
                if photos[bot.name] != nil { photos[bot.name] = nil }
                photoBook.forget(bot.name)
                continue
            }
            let revision = bot.metaRevision ?? 0
            if photoBook.needsFetch(bot.name, revision: revision) { fetchPhoto(bot, revision: revision) }
        }
    }

    /// A face asked for a photo the face cache dropped under memory pressure. Nothing else fetches
    /// it again, so the face draws the Bot's own face while this fetches the same revision, once.
    private func photoMissed(_ key: String) {
        guard let (name, revision) = FacePhotoBook.parse(key, scope: botID.uuidString), photos[name] == key,
              let bot = profiles.first(where: { $0.name == name }), photoBook.missed(name, revision: revision)
        else { return }
        photos[name] = nil
        fetchPhoto(bot, revision: revision)
    }

    private func fetchPhoto(_ bot: BotProfile, revision: Int) {
        let name = bot.name
        let isPhoto = bot.meta.imageKind == "photo"
        let key = FacePhotoBook.key(scope: botID.uuidString, name: name, revision: revision)
        let ticket = photoBook.begin(name, revision: revision)
        photoTasks[ticket] = Task { [weak self] in
            defer { self?.photoTasks[ticket] = nil }
            guard let self else { return }
            let result = try? await self.request("profiles.get_asset", ["name": .string(name), "asset": .string("avatar")])
            // A finish from before a reset or a newer fetch changes nothing (`FacePhotoBook.finish`).
            guard let result, !Task.isCancelled else {
                self.photoBook.finish(name, ticket: ticket, outcome: .failed) // asked again at the next refresh
                return
            }
            guard let data = result["data"]?.stringValue, data.hasPrefix("data:image/") else {
                self.photoBook.finish(name, ticket: ticket, outcome: .absent) // the backend has none; don't ask again
                return
            }
            if !isPhoto, Self.isBackfilledFace(data) {
                if self.photoBook.finish(name, ticket: ticket, outcome: .absent), self.photos[name] != nil { self.photos[name] = nil }
                return
            }
            // Decode and downsample off the main thread; faces never draw above ~100 pt.
            let image = await FaceImageCache.prepare(dataURL: data, key: key)
            guard !Task.isCancelled else {
                self.photoBook.finish(name, ticket: ticket, outcome: .failed)
                return
            }
            // A picture that doesn't decode leaves the drawn face, and isn't asked for again.
            guard image != nil else {
                self.photoBook.finish(name, ticket: ticket, outcome: .absent)
                return
            }
            if self.photoBook.finish(name, ticket: ticket, outcome: .photo), self.photos[name] != key { self.photos[name] = key }
        }
    }

    /// A 160×160 PNG is Desktop's raster of a drawn face.
    nonisolated static func isBackfilledFace(_ dataURL: String) -> Bool {
        guard dataURL.hasPrefix("data:image/png"), let comma = dataURL.firstIndex(of: ",") else { return false }
        let header = String(dataURL[dataURL.index(after: comma)...].prefix(44))
        guard let bytes = Data(base64Encoded: header, options: .ignoreUnknownCharacters), bytes.count >= 24 else { return false }
        let width = bytes[16..<20].reduce(0) { $0 << 8 | Int($1) }
        let height = bytes[20..<24].reduce(0) { $0 << 8 | Int($1) }
        return width == 160 && height == 160
    }

    // MARK: - Bot Chats

    func conversation(for name: String) -> ConversationModel {
        // Read so views showing a Bot's chat move to the new one after a fresh start (§1.5).
        _ = freshStarts[name]
        if let existing = conversations[name] { return existing }
        let conversation = ConversationModel(roster: self, botName: name, workspace: workspace)
        conversations[name] = conversation
        return conversation
    }

    /// Finds the Bot's canonical "Bot Chat" (by exact title, the identity Desktop uses).
    ///
    /// Fails closed: a lookup error never reads as "no chat", or the app would mint a
    /// second forever-chat.
    func resolveBotChat(_ name: String) async throws -> String? {
        if let canonical = bot(named: name)?.canonicalSession { return canonical.resolvedID }
        let result = try await request("session.list", [
            "profile": .string(name), "title": .string(botChatTitle), "include_hidden": .bool(true), "limit": .number(200),
        ])
        guard case .array(let sessions)? = result["sessions"] else {
            throw HermesError.invalidResponse("session.list")
        }
        if let row = sessions.first, let id = row["resolved_id"]?.stringValue ?? row["id"]?.stringValue {
            return id
        }
        return nil
    }

    func turnFinished(in name: String) {
        workspace?.activity.botReplied(name)
        Task {
            await refresh()
            // Only while someone can be reading it: a Bot writing in a chat left open in the
            // background, behind other apps or a locked screen is news (`docs/inbox.md` §4).
            if openBot == name, Self.isInFront { markRead(name) }
        }
    }

    // MARK: - Archive and Start Fresh (docs/bots-groups-skills.md §1.5)

    /// Where a Bot's Archive and Start Fresh stands, by profile name: asking, archiving, or what
    /// went wrong. The chat screen shows the alert, the toast or the error from it.
    enum StartFreshStep: Equatable {
        case confirming
        case archiving
        case failed(String)
    }

    var startFresh: [String: StartFreshStep] = [:]

    /// When each Bot's chat last started fresh on this device, for the divider at its top.
    private(set) var freshStarts: [String: Date] = [:] {
        didSet {
            UserDefaults.standard.set(freshStarts.mapValues(\.timeIntervalSince1970), forKey: Self.freshStartsKey(botID))
        }
    }

    static func freshStartsKey(_ id: UUID) -> String { "botFreshStarts.\(id.uuidString)" }

    /// The gateway was removed: the dividers it kept go with it.
    static func forgetFreshStarts(_ id: UUID) {
        UserDefaults.standard.removeObject(forKey: freshStartsKey(id))
    }

    /// An archive is under way for this Bot: its chat's buttons wait for it.
    func isStartingFresh(_ name: String) -> Bool { startFresh[name] == .archiving }

    /// Archives the Bot's chat on Hermes and opens a new one in its place. The Bot keeps its
    /// memory, skills and settings; the archived chat stays on Hermes with all its messages. A
    /// refusal leaves everything as it was and says why. Only while no reply runs.
    func archiveAndStartFresh(_ name: String) async {
        let old = conversations[name]
        guard !isStartingFresh(name), old?.isWorking != true else { return }
        startFresh[name] = .archiving
        do {
            if let id = try await resolveBotChat(name) ?? old?.sessionID {
                let client = client
                try await BotChatArchive(
                    setArchived: { try await client.setArchived($0, storedSessionID: id, profile: name) },
                    title: { try await client.sessionTitle(storedSessionID: id, profile: name) }
                ).run()
            }
        } catch {
            let failure = BotChatArchive.Failure(error)
            // The chat went away on its own: Try Again looks for the Bot's chat afresh.
            if failure == .notFound { await refresh() }
            startFresh[name] = .failed(failure.localizedDescription)
            return
        }
        await old?.letGoForFreshStart()
        conversations[name] = nil
        // The archived chat leaves the roster before the new one looks for the Bot's chat.
        await refresh()
        freshStarts[name] = .now
        let fresh = conversation(for: name)
        // What the person was writing and Up Next go to the new chat with them. Taken only now, so
        // what they typed or changed while the chat was archived comes along.
        if let old, old !== fresh { fresh.pickUp(from: old) }
        startFresh[name] = nil
        fresh.loadIfNeeded()
        fresh.freshStartEnded()
    }

    // MARK: - Editing Bots

    /// Read → merge → compare-and-swap write of `ui_meta['hermes-bots']`, retried on conflict.
    func saveMeta(for name: String, _ change: @escaping ([String: JSONValue]) -> [String: JSONValue]) async throws {
        for _ in 0..<3 {
            let listed = try await request("profiles.list", ["include_sessions": .bool(false)])
            guard case .array(let rows)? = listed["profiles"], let row = rows.first(where: { $0["name"]?.stringValue == name }) else {
                throw HermesError.notFound(message: String(localized: "That Bot no longer exists."))
            }
            var base: [String: JSONValue] = [:]
            if case .object(let namespace)? = row["ui_meta"]?["hermes-bots"] { base = namespace }
            base["chat"] = nil
            var params: [String: JSONValue] = [
                "name": .string(name),
                "ui_meta": .object(["hermes-bots": .object(change(base))]),
            ]
            if let revision = row["ui_meta_revisions"]?["hermes-bots"] {
                params["ui_meta_expected_revisions"] = .object(["hermes-bots": revision])
            }
            let result = try await request("profiles.configure", params)
            if result["ok"]?.boolValue == true {
                await refresh()
                return
            }
            guard result["applied"]?["ui_meta_conflicts"] != nil else {
                throw HermesError.unsupportedServer
            }
        }
        throw HermesError.server(status: 409, code: nil, message: String(localized: "Someone else changed this Bot at the same time. Try again."))
    }

    func setPinned(_ name: String, _ pinned: Bool) async throws {
        try await saveFlag("pinned", pinned, for: name)
    }

    func setHidden(_ name: String, _ hidden: Bool) async throws {
        try await saveFlag("hidden", hidden, for: name)
    }

    /// Pin and Hide show at once: the roster moves now, and roster reads keep the change while
    /// `saveMeta` takes it to the gateway (three calls, a minute or more on a busy Mac). A failure
    /// moves it back and throws.
    private func saveFlag(_ key: String, _ on: Bool, for name: String) async throws {
        let value: JSONValue = on ? .bool(true) : .null
        let previous = bot(named: name)?.meta.raw[key]
        let token = UUID()
        pendingFlags[name, default: [:]][key] = (value, token)
        apply(profiles, fromGateway: false)
        // Only the newest call for this flag clears it, or puts it back.
        func isOwn() -> Bool { pendingFlags[name]?[key]?.token == token }
        func release() {
            pendingFlags[name]?[key] = nil
            if pendingFlags[name]?.isEmpty == true { pendingFlags[name] = nil }
        }
        do {
            try await saveMeta(for: name) { meta in
                var meta = meta
                meta[key] = on ? .bool(true) : nil
                return meta
            }
            if isOwn() { release() }
        } catch {
            guard isOwn() else { throw error }
            release()
            var restored = profiles
            if let index = restored.firstIndex(where: { $0.name == name }) {
                restored[index].meta.raw[key] = previous
                apply(restored, fromGateway: false)
            }
            throw error
        }
    }

    /// Desktop's "New Agent": a profile, its look, then its Bot Chat with a hello.
    func createBot(_ draft: BotDraft, copySetupFromPrimary: Bool) async throws -> String {
        let slug = uniqueSlug(for: draft.title)
        let role = draft.role.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var params: [String: JSONValue] = [
            "name": .string(slug),
            "description": .string(role.isEmpty ? title : "\(title) — \(role)"),
            "no_skills": .bool(false),
            "share_auth": .bool(true),
            "soul": .string(Self.soul(title: title, role: role, slug: slug)),
        ]
        if copySetupFromPrimary { params["clone_from"] = .string("default") }
        _ = try await request("profiles.create", params, timeout: .seconds(120))
        let created = Date.now.timeIntervalSince1970 * 1000
        try await saveMeta(for: slug) { meta in
            var meta = meta
            meta["title"] = .string(title)
            meta["shape"] = .string(draft.shape.rawValue)
            meta["color"] = .string(draft.colorValue)
            meta["imageKind"] = .string("shape")
            meta["custom"] = .bool(true)
            meta["created"] = .number(created.rounded())
            return meta
        }
        // A fresh profile has none of the root's plugins (a copied setup has them already).
        workspace?.plugins.botCreated()
        // A Bot without a usable model would only fail its hello; skip it then.
        let check = try? await request("setup.runtime_check", ["profile": .string(slug)], timeout: .seconds(30))
        if check?["ok"]?.boolValue != false {
            conversation(for: slug).sendKickoff()
        }
        return slug
    }

    func updateBot(_ name: String, draft: BotDraft, originalRole: String?) async throws {
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        try await saveMeta(for: name) { meta in
            var meta = meta
            meta["title"] = title.isEmpty ? nil : .string(title)
            // Only what the person changed: saving a new role mustn't repaint the face.
            if draft.changesShape { meta["shape"] = .string(draft.shape.rawValue) }
            if draft.changesColor { meta["color"] = .string(draft.colorValue) }
            if draft.changesShape || draft.changesColor {
                meta["custom"] = .bool(true)
                if meta["imageKind"]?.stringValue != "photo" { meta["imageKind"] = .string("shape") }
            }
            return meta
        }
        let role = draft.role.trimmingCharacters(in: .whitespacesAndNewlines)
        if role != (originalRole ?? "") {
            let label = title.isEmpty ? (bot(named: name)?.title ?? name) : title
            _ = try await request("profiles.configure", [
                "name": .string(name), "description": .string(role.isEmpty ? "" : "\(label) — \(role)"),
            ])
            await refresh()
        }
    }

    /// Saves a Bot profile's default model and provider via `profiles.configure`
    /// (`tui_gateway/methods_profiles.py` `_configure_model`). Returns a confirmation message
    /// without writing when Hermes flags an expensive model and `confirmExpensive` is false.
    func configureBotModel(_ name: String, selection: ModelSelection, confirmExpensive: Bool = false) async throws -> String? {
        var params: [String: JSONValue] = [
            "name": .string(name),
            "model": .string(selection.model),
            "provider": .string(selection.provider),
        ]
        if confirmExpensive {
            params["confirm_expensive_model"] = .bool(true)
        }
        let result = try await request("profiles.configure", params)
        if result["confirm_required"]?.boolValue == true {
            return result["confirm_message"]?.stringValue ?? result["warning"]?.stringValue ?? ""
        }
        guard result["ok"]?.boolValue != false else {
            throw HermesError.unsupportedServer
        }
        await refresh()
        return nil
    }

    /// `Research Buddy` → `research-buddy`, unique on this backend.
    func uniqueSlug(for title: String) -> String {
        var base = BotMentions.slug(title)
        if base.isEmpty || !(base.first?.isLetter == true || base.first?.isNumber == true) { base = "bot" }
        base = String(base.prefix(60))
        let taken = Set(profiles.map(\.name) + profiles.flatMap(\.previousNames))
        var candidate = base
        var counter = 2
        while taken.contains(candidate) || candidate == "default" {
            candidate = "\(base)-\(counter)"
            counter += 1
        }
        return candidate
    }

    static func soul(title: String, role: String, slug: String) -> String {
        var text = "# \(title)\n\n"
        if !role.isEmpty { text += "**Role:** \(role)\n\n" }
        text += "You are \(title), a persistent named agent (profile `\(slug)`) on this machine.\n"
        text += "You keep your own memory, skills, and conversation history across sessions."
        return text
    }

    // MARK: - Routines

    /// The Bot's routines: its cron jobs. Older backends ignore `profile`, so their
    /// lists are narrowed to jobs tagged `[bot:<name>]`.
    func routines(for name: String) async throws -> [BotRoutine] {
        let result = try await request("cron.manage", [
            "action": .string("list"), "profile": .string(name), "include_disabled": .bool(true),
        ], timeout: .seconds(90))
        try Self.checkCron(result)
        guard case .array(let jobs)? = result["jobs"] else { return [] }
        let routines = jobs.compactMap(BotRoutine.init(json:))
        return result["scoped"] == nil ? routines.filter { $0.taggedBot == name } : routines
    }

    /// The routine the gateway made (`job` in the answer), when it says.
    func addRoutine(for name: String, title: String, prompt: String, schedule: String, deliverToBotChat: Bool) async throws -> BotRoutine? {
        let result = try await request("cron.manage", [
            "action": .string("add"),
            "profile": .string(name),
            "name": .string("[bot:\(name)] \(title.trimmingCharacters(in: .whitespacesAndNewlines))"),
            "schedule": .string(schedule),
            "prompt": .string(prompt),
            "deliver": .string(deliverToBotChat ? "bot-chat" : "local"),
        ])
        try Self.checkCron(result)
        return result["job"].flatMap(BotRoutine.init(json:))
    }

    /// The routine as the gateway has it now (`job` in the answer), when it says.
    func setRoutine(_ routine: BotRoutine, paused: Bool, for name: String) async throws -> BotRoutine? {
        let result = try await request("cron.manage", [
            "action": .string(paused ? "pause" : "resume"), "profile": .string(name), "name": .string(routine.id),
        ])
        do {
            try Self.checkCron(result)
        } catch {
            throw (paused ? RoutineRefusal.pause(error) : nil) ?? error
        }
        return result["job"].flatMap(BotRoutine.init(json:))
    }

    func removeRoutine(_ routine: BotRoutine, for name: String) async throws {
        let result = try await request("cron.manage", [
            "action": .string("remove"), "profile": .string(name), "name": .string(routine.id),
        ])
        try Self.checkCron(result)
    }

    func runRoutineNow(_ routine: BotRoutine, for name: String) async throws {
        do {
            try await client.triggerRoutine(id: routine.id, profile: name)
        } catch {
            throw RoutineRefusal.runNow(error) ?? error
        }
    }

    private static func checkCron(_ result: JSONValue) throws {
        if result["success"]?.boolValue == false {
            throw HermesError.server(status: 400, code: nil, message: result["error"]?.stringValue)
        }
    }
}

/// One Bot's face and name for the group chat rows (`BotRoster.memberFace(named:)`).
@Observable
final class MemberFace {
    var appearance: BotAppearance?
    var title: String?

    init(appearance: BotAppearance?, title: String?) {
        self.appearance = appearance
        self.title = title
    }
}

/// One Bot's own box (`BotRoster.botSlot(_:)`): what its row in the list, its tile and its face
/// show of the roster, so they redraw when that Bot changes and not when another one does.
@Observable
final class BotSlot {
    /// The Bot's profile, updated only when that Bot's profile changes.
    var profile: BotProfile?
    /// Its photo, as a `FaceImageCache` key.
    var photo: String?
    /// Its other chats, newest first.
    var otherChats: [BotOtherChat] = []
    /// When each of its other chats was last read here, by chat key.
    var readMarks: [String: Date] = [:]
    /// Its other chat on screen, by key.
    var openChatKey: String?
    /// The turn it runs answering another Bot, where no events reach the app.
    var elsewhere: ElsewhereTurn?
    /// A background worker of its beat in the last 150 s.
    var working = false
    /// Wrote in the last 90 s, or a worker beat in the last 150 s.
    var active = false
    /// It has news the person hasn't seen.
    var unread = false
    var isHidden = false
}

/// What the New Bot and Edit Bot sheets collect.
struct BotDraft: Equatable {
    var title = ""
    var role = ""
    var shape: BotAppearance.Shape = .squircle
    var hue = 210
    /// The look the Bot had when Edit Bot opened (nil for a new Bot). Saving writes the colour or
    /// shape only when the person picked another one, so a colour between swatches, a hex colour
    /// or the one Hermes derives from the name stays as it was.
    private(set) var startHue: Int?
    private(set) var startShape: BotAppearance.Shape?

    var changesColor: Bool { hue != startHue }
    var changesShape: Bool { shape != startShape }

    /// Desktop's swatches: `hsl(H 68% 58%)` in 30° steps.
    var colorValue: String { "hsl(\(hue) 68% 58%)" }

    static let hues = Array(stride(from: 0, to: 360, by: 30))

    /// Spoken names for the swatches.
    static func colorName(_ hue: Int) -> String {
        switch hue {
        case 0: String(localized: "Red")
        case 30: String(localized: "Orange")
        case 60: String(localized: "Yellow")
        case 90: String(localized: "Lime")
        case 120: String(localized: "Green")
        case 150: String(localized: "Mint")
        case 180: String(localized: "Cyan")
        case 210: String(localized: "Sky blue")
        case 240: String(localized: "Blue")
        case 270: String(localized: "Violet")
        case 300: String(localized: "Magenta")
        default: String(localized: "Pink")
        }
    }

    init() {}

    init(bot: BotProfile, appearance: BotAppearance) {
        title = bot.title
        role = bot.role ?? ""
        shape = appearance.shape
        hue = Self.hue(of: bot.meta.color) ?? Self.nearestSwatch(Double(BotAppearance.stringHash(bot.name) % 360))
        startHue = hue
        startShape = shape
    }

    /// The hue of an `hsl(...)` value, at its nearest swatch.
    static func hue(of color: String?) -> Int? {
        guard let color, color.lowercased().hasPrefix("hsl("),
              let first = color.dropFirst(4).split(whereSeparator: { " ,".contains($0) }).first, let value = Double(first)
        else { return nil }
        return nearestSwatch(value)
    }

    /// 345° is red (0°), not pink (330°): the nearest swatch, not the one below.
    static func nearestSwatch(_ hue: Double) -> Int {
        let degrees = (Int(hue.rounded()) % 360 + 360) % 360
        return (degrees + 15) / 30 * 30 % 360
    }
}

/// One of a Bot's other chats, for the prompts that rename or delete it.
struct BotChatRef: Identifiable, Hashable {
    let bot: String
    let id: String
    let title: String
}
