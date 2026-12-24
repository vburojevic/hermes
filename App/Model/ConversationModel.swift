import Foundation
import HermesKit
import HermesPush
import Observation
import os
import SwiftUI

/// One conversation: its transcript, the turn in flight and the composer draft.
@MainActor
@Observable
final class ConversationModel: Identifiable {
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "chat")

    enum LoadState: Equatable {
        case idle, loading, loaded
        case failed(Problem)
    }

    let id = UUID()
    /// Identity that survives compression rotations (lineage root, or the first session id).
    private(set) var stableKey: String?
    /// The chat's key in the inbox (`UnreadStore`): its Bot, or its session.
    var inboxKey: String? {
        if isOtherBotChat { return stableKey }
        return botName.map(UnreadStore.botKey) ?? stableKey
    }
    /// ⌘↓ (Jump to Latest): bumped, the transcript goes to the end.
    var jumpToLatestRequests = 0
    /// The transcript is scrolled up from the end (⌘↓ is offered only then, so at the end it still
    /// moves the composer's cursor).
    var isReadingBack = false
    /// The live session id used for API calls; compression can change it.
    private(set) var sessionID: String? {
        didSet {
            // A call made here before the first message belongs to the chat that message created.
            if oldValue == nil, let sessionID { TalkCenter.shared.fileCalls(of: self, in: sessionID) }
        }
    }

    private(set) var items: [TranscriptItem] = [] {
        didSet {
            rowsVersion &+= 1
            lastLineVersion &+= 1
            syncDerivedState()
            refreshWidgetFacts()
            publishBotWidgetReply()
        }
    }
    /// Counts changes to what the chat list's last line is read from (`rowLastLine`): the rows,
    /// the message on its way and a turn that ended. It's worked out again only when they moved.
    @ObservationIgnored private(set) var lastLineVersion = 0
    @ObservationIgnored private var announcedLineVersion = 0
    @ObservationIgnored private var lineSawFinishedTurn = false
    /// When the answer the Bot widget last heard about finished (`publishBotWidgetReply`).
    @ObservationIgnored private var widgetReplyMark: Date?
    private(set) var loadState: LoadState = .idle
    /// The user message of the turn in flight, shown until the server transcript has it.
    private(set) var pendingUser: UserEntry? { didSet { rowsVersion &+= 1; lastLineVersion &+= 1; syncDerivedState(); refreshWidgetFacts() } }
    /// What the chat's rows say about its widgets: answers, questions moved past (`docs/widgets.md` §5).
    private(set) var widgetFacts = WidgetChatFacts()
    @ObservationIgnored fileprivate var widgetHostStorage: WidgetHost?
    /// The turn in flight. Changes with every streamed token: only the transcript reads it
    /// directly; everything else reads the mirrors below. Observed by hand, so streamed words
    /// can go in without redrawing the transcript for each one (`applyToLive`).
    private(set) var live: LiveTurn? {
        get {
            access(keyPath: \.live)
            return liveStorage
        }
        set {
            withMutation(keyPath: \.live) { liveStorage = newValue }
            // Cleared outside a turn's finish (a refusal, a send given back): the next turn's
            // events held meanwhile never wait for a finish that won't come.
            if newValue == nil, nextTurn.isHolding, !isFinishing {
                Task { @MainActor [weak self] in self?.releaseNextTurn() }
            }
            wordsRedraw?.cancel()
            wordsRedraw = nil
            liveVersion &+= 1
            syncDerivedState()
        }
    }
    @ObservationIgnored private var liveStorage: LiveTurn?
    /// Words that went into the turn since the transcript last heard of it.
    @ObservationIgnored private var wordsRedraw: Task<Void, Never>?
    @ObservationIgnored private var liveVersion = 0
    @ObservationIgnored private var liveSnapshot: (version: Int, row: AssistantTurn?)?

    /// The live turn as drawn. Its snapshot cleans the whole streamed text and relates its edits:
    /// made at most once per change to the turn, when something reads it, rather than on each of
    /// the many reads of `rows` (several events can change the turn between two frames, so it
    /// isn't made on every change either). Reading `live` keeps whoever reads this observing it.
    private var liveRow: AssistantTurn? {
        let current = live
        if let liveSnapshot, liveSnapshot.version == liveVersion { return liveSnapshot.row }
        let row = current?.snapshot
        liveSnapshot = (liveVersion, row)
        return row
    }
    /// A message whose answer was lost and that Hermes hasn't shown yet (`LostPrompt`): its card
    /// offers Send Again until the stored chat has it.
    @ObservationIgnored private var unconfirmed: LostPrompt?
    /// When the turn running at the last attach started (`turn_started_at`), to tell a turn Hermes
    /// took for a lost send from an older one.
    @ObservationIgnored private var attachedTurnStartedAt: Date?
    /// The running turn's `inflight.user` text reported on the last attach (`session.resume`),
    /// used to require positive prompt ownership (never a time-only heuristic) before confirming
    /// deferred voice Cancel/Steer after a lost submit receipt.
    @ObservationIgnored private var attachedInflightUser: String?
    /// The gateway's queued prompt head reported on the last attach (`session.resume`).
    @ObservationIgnored private var attachedQueuedHead: String?
    /// All non-hidden queued prompts reported on the last attach (`session.resume`), in execution order.
    @ObservationIgnored private var attachedQueuedPrompts: [String] = []
    /// Whether the last attach (`session.resume`) used session-authority `pending` entries.
    @ObservationIgnored private var attachedUsesAuthorityPending = false
    /// The `execution_generation` reported on the last attach (`session.resume`), used to detect
    /// predecessor-to-successor generation transitions during lost-receipt recovery.
    @ObservationIgnored private var attachedExecutionGeneration: Int?
    /// An admitted delegated voice turn on an idle session-authority chat waiting for its first
    /// turn event before correlating ownership against `session.resume`.
    @ObservationIgnored private var pendingAuthorityVerification: (turnID: String, submittedPrompt: String, item: QueuedFollowUp, resumeSessionID: String)?
    /// This connection's hold on the chat's session under Hermes 1.0 (`subscription_id` from
    /// `session.resume`), which `session.detach` names.
    @ObservationIgnored private var attachedSubscriptionID: String?
    /// Set once cache eviction drops this model, so a late `session.resume` never reattaches it.
    @ObservationIgnored private var isEvicted = false
    /// An in-flight `session.resume` attach: protects this model from cache eviction until the
    /// reply's running/queued/open-request state has been applied, coalesces rapid reopens onto
    /// the same RPC, and lets `letGoOfSession()` wait before deciding whether the chat is idle.
    @ObservationIgnored private let pendingAttachment = ConversationCacheEviction.PendingAttachment()
    /// Why the last turn didn't finish, shown under the transcript.
    private(set) var turnError: TurnFailure? {
        didSet { if turnError != oldValue { workspace?.activity.conversationChanged() } }
    }
    private(set) var isStopping = false
    /// The turn has ended and its transcript is being fetched; sending waits for it.
    private(set) var isFinishing = false {
        didSet { if isFinishing != oldValue { watchStuckTurn() } }
    }
    /// The turn `finishTurn` is reading the stored rows of: only that call clears `isFinishing`,
    /// not one a stuck-turn settle already gave up on (`settleStuckTurn`).
    @ObservationIgnored private var finishingTurn: UUID?
    /// The message going out hasn't been taken by the gateway yet (`docs/chat.md` §4): its bubble
    /// says "Sending…", then after a moment "Waiting for <Mac>…", until Hermes has it. A busy or
    /// away Mac only makes it wait; it's never given back for that.
    enum Delivery: Equatable { case sending, waiting }
    @ObservationIgnored private var delivery: Delivery?
    /// What the bubble says of it: nothing for a quick gateway (its answer comes first), "Sending…"
    /// after half a second, "Waiting for <Mac>…" once it's away, busy or 10 s have gone.
    private(set) var deliveryNote: Delivery? {
        didSet { if deliveryNote != oldValue { syncDerivedState() } }
    }
    @ObservationIgnored private var deliveryWatch: Task<Void, Never>?
    /// The message going out, kept on the device once it waits (`OutboxItem`).
    @ObservationIgnored private var outgoing: OutboxItem?
    /// The message going out is kept on the device before it waits: a voice message while the
    /// gateway transcribes it.
    @ObservationIgnored private var outgoingIsKept = false
    /// The gateway is transcribing the voice message going out (`docs/voice.md` §2): the live line
    /// says so.
    private(set) var isTranscribingVoice = false
    /// Messages a previous run of the app kept and never saw taken: looked for in the stored chat
    /// once it loads (`settleOutbox`).
    @ObservationIgnored private var keptFromBefore: [OutboxItem] = []
    /// A brand-new chat's first message on its way (`WaitingChat`): once it waits, kept on the
    /// device with the chat, listed meanwhile, and sent again after a relaunch (`docs/chat.md` §4).
    @ObservationIgnored private(set) var waitingChat: WaitingChat?
    /// The id a new chat is asked for under over the API server, and the key it's created with over
    /// the socket: the same on every try, so Hermes makes it once.
    @ObservationIgnored private var newChatID: String?
    @ObservationIgnored private var newChatCreateKey = UUID().uuidString
    /// The name `/new <name>` gave this chat before it has a session: its create stores it.
    @ObservationIgnored var newChatTitle: String?
    /// "Reconnecting…" while a detached run's event stream is down. Cleared only when set: every
    /// streamed piece clears it, and a write redraws the chat as the words' own redraw waits
    /// (`applyToLive`).
    private(set) var connectionNote: String? { didSet { syncDerivedState() } }
    /// Increments whenever a turn completes, for haptics and scroll anchoring.
    private(set) var completedTurns = 0
    private(set) var sentTurns = 0
    /// The newest reply as the latest turn was sent. Talk never reads it as that turn's reply,
    /// even when it settles after the send (a reply talked over, `docs/voice.md` §11).
    private(set) var latestBeforeSent: String?
    /// Increments whenever a follow-up redirected the running turn: its reply comes as a new live
    /// turn, which Talk reads in place of the one stopped (`docs/voice.md` §4.2).
    private(set) var redirects = 0

    var draft = "" {
        didSet {
            let has = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            if has != hasDraftText {
                hasDraftText = has
                if has, isWorking { Task { await SteerTip.typedWhileWorking.donate() } }
            }
            // A pill whose text was edited away goes with it.
            if !draftReferences.isEmpty {
                let valid = MessageParts.valid(draftReferences, in: draft)
                if valid != draftReferences { draftReferences = valid }
            }
        }
    }
    /// Bots and gateway files picked into the draft, where their plain form sits in it
    /// (`composerReferences`). The composer draws each as one atomic pill.
    var draftReferences: [MessageReference] = []
    /// A command waiting for its argument (`composerCommand`): the pill starts the field and
    /// the draft is the argument.
    var draftCommand: String?
    /// Changes only when the draft goes from empty to not, so views can react cheaply.
    private(set) var hasDraftText = false
    /// The person is dictating into the composer (its face listens).
    var isDictating = false
    /// What the running turn is doing, for its Bot's face: thinking (`message.start`, reasoning),
    /// working while a tool runs, idle once it's done. Changes only when the mood does.
    private(set) var turnMood: BotMood = .idle
    /// The running turn's reply has words: what VoiceOver says once ("Replying"), never per word.
    private(set) var isReplying = false
    /// The gateway put this chat to sleep (`session.reclaimed`); the next message wakes it.
    private(set) var isResting = false
    var attachments: [ImageAttachment] = []
    /// Documents going with the next message.
    var files: [FileAttachment] = []
    /// What couldn't be attached, one "Can't Attach" alert for the composer and a drop on the
    /// chat alike (`docs/errors.md` §10.1).
    var attachProblems: [Problem] = []
    /// Skills chosen from the "/" menu for the next message, up to five (`composerSkills`).
    var skills: [String] = []
    /// The standing goal set with `/goal`, pinned above the composer until cleared.
    var goal: String? {
        didSet {
            guard goal != oldValue, let key = stableKey else { return }
            UserDefaults.standard.set(goal, forKey: "goal.\(key)")
        }
    }
    /// Command cards and notes made here: the server doesn't keep them, so they're put back
    /// after the item they followed whenever the transcript reloads. An answered question goes
    /// into its turn's reply (`QuestionPlacement`), or is hidden while its anchor isn't loaded.
    @ObservationIgnored private var localItems: [(after: String?, uid: String?, held: SessionMessage?, visible: Bool, item: TranscriptItem)] = []
    /// Receipts from the running turn: shown between its message and its reply.
    private var turnReceipts: [TranscriptItem] = [] { didSet { rowsVersion &+= 1 } }
    /// Receipts from a turn held on screen (`heldOver`) before Hermes stored its message: they
    /// stay after that turn, and go after its message once that is stored, by the turn's ids
    /// (`TurnPlacement.answersAnchor`). The newest stored message can be an older turn's then.
    @ObservationIgnored private var heldReceipts: [TranscriptItem] = []
    /// The stored rows behind `items` (the newest pages; see `hasEarlierMessages`).
    @ObservationIgnored private var rawMessages: [SessionMessage] = []
    /// Older messages exist on the gateway beyond `rawMessages`; scrolling up fetches them
    /// (`loadEarlier`). Chats open on their newest page only.
    private(set) var hasEarlierMessages = false
    private(set) var isLoadingEarlier = false
    /// When the transcript last arrived from the gateway: a reconnect right after needn't fetch it again.
    @ObservationIgnored private var lastFetchedAt: Date?
    /// The transcript load under way, if any.
    @ObservationIgnored private var fetchToken: UUID?
    private var isFetching: Bool { fetchToken != nil }
    /// The roster said the Bot Chat moved while a fetch was out: fetch once more after it, rather
    /// than throw away a fetch a busy Mac may be nearly done with (`botRosterChanged`).
    @ObservationIgnored private var fetchAgain = false
    /// Sent once the transcript has loaded (a branch made by Edit and Resend).
    @ObservationIgnored private var sendOnLoad: String?
    /// Editing an earlier message (`composerEditing`): sending branches from just before it.
    var editing: UserEntry?
    /// Reply with quotes (`replyBar`, `replyQuotes`, `docs/inbox.md` §4): up to three passages and
    /// who said each, until the message goes, by any Send (`docs/follow-ups.md` §1), or each is
    /// removed.
    var replyingTo = QuotedReply.Draft()
    #if os(macOS)
    /// Words selected in one of this chat's finished replies, for Reply beside them and Chat →
    /// Reply to Selection (`docs/inbox.md` §4).
    let selectedWords = SelectedReplyWords()
    #endif
    /// A row to flash in the transcript (the passage just quoted, or a quote's source): bumped
    /// each time.
    private(set) var flashRequest: FlashRequest?

    struct FlashRequest: Equatable {
        var rowID: String
        var count: Int
        /// A passage just quoted flashes where it is; any other row is scrolled to first when it
        /// isn't on screen.
        var why: QuotedReply.Flash = .shown
        /// False under Reduce Motion or Low Power Mode on the Mac's Return to Source: the row is
        /// brought up and marked at once, with nothing animated (`docs/inspector.md` §2.10).
        var animated = true
        /// The Mac chat window that should show it, when the chat is open in more than one.
        var window: UUID?
    }
    /// Emoji Hermes put on messages (`message.reaction`), by row id.
    private(set) var reactions: [String: [String]] = [:]
    /// Background processes Hermes started in this chat (`docs/background-processes.md`): output
    /// as it streams, the gateway's list for how each one is (exits come only from there), and the
    /// call that started each. The Terminal reads this one, live.
    private(set) var processTracker = ProcessTracker()
    /// What the steps and the composer chip show of them: the tracker, with output caught up at
    /// most twice a second (§4).
    private(set) var processes: [BackgroundProcess] = []
    /// A process that finished in the last 4 s: the chip shows its check (§5).
    @ObservationIgnored private var justFinishedProcess: String?
    /// The composer's chip (`processChip`), set when what it says changes.
    private(set) var processChip = ProcessChip.hidden
    /// What the chip's long-press offers to stop, set when it changes.
    private(set) var stoppableProcesses: [StoppableProcess] = []

    struct StoppableProcess: Identifiable, Equatable {
        let id: String
        let name: String
        let isStopping: Bool
    }
    @ObservationIgnored private var justFinishedReset: Task<Void, Never>?
    @ObservationIgnored private var processesPublishedAt = Date.distantPast
    @ObservationIgnored private var processesPublish: Task<Void, Never>?
    /// Looks for exits while something runs: every 5 s with the chat on screen, every 30 s
    /// otherwise (§1).
    @ObservationIgnored private var processWatch: Task<Void, Never>?
    @ObservationIgnored private var isOnScreen = false
    /// The person has opened this chat since the app launched (`UpNext.Chat.opened`).
    @ObservationIgnored private var openedSinceLaunch = false
    /// A new chat kept from before a relaunch, set up by the app itself (`WaitingChat`): until the
    /// person opens it, its Up Next waits, even after the turn of the message that went again.
    @ObservationIgnored private var keptFromRelaunch = false
    @ObservationIgnored private var processWatchID = 0
    /// Fetches the chat again while its stored rows stop mid-turn (`watchMidTurn`).
    @ObservationIgnored private var midTurnWatch: Task<Void, Never>?
    /// Finding out whether a stored turn that stops mid-work, with nothing running, died there
    /// (`recoverStoredMidTurn`).
    @ObservationIgnored private var midTurnRecovery: Task<Void, Never>?
    /// The last stored row of a turn that died mid-work: it shows as stopped there, not working
    /// (`TranscriptBuilder.settleMidTurn`), until a row is stored after it. Kept on the device, so
    /// the next launch shows it stopped at once (`KeptTurn`).
    private var midTurnEndedAt: Int? {
        get { keptTurn.stoppedAt }
        set { keptTurn.stoppedAt = newValue }
    }
    /// Asking the run this device started over the API server, whose end it never heard, how it
    /// stands (`askUnheardRun`).
    @ObservationIgnored private var unheardRunCheck: Task<Void, Never>?
    /// The stored turn whose run couldn't be asked within the recovery's minute: it says so, with
    /// Reload, which asks again (`TranscriptBuilder.loseMidTurn`).
    @ObservationIgnored private var midTurnLost: (row: Int, reason: LostTurn)?
    @ObservationIgnored private let keptTurns = KeptTurns()
    @ObservationIgnored private var keptTurnRead: (chat: String, turn: KeptTurn)?
    /// What the device keeps of this chat's last turn across launches (`KeptTurn`, `docs/chat.md` §2).
    private var keptTurn: KeptTurn {
        get {
            guard let chat = cacheKey else { return KeptTurn() }
            if let keptTurnRead, keptTurnRead.chat == chat { return keptTurnRead.turn }
            let turn = keptTurns.turn(for: chat)
            keptTurnRead = (chat, turn)
            return turn
        }
        set {
            guard let chat = cacheKey, newValue != keptTurn else { return }
            keptTurnRead = (chat, newValue)
            keptTurns.set(newValue, for: chat)
        }
    }
    /// Bumped by `cancelAll`: a look still on its way doesn't start watching again.
    @ObservationIgnored private var processGeneration = 0
    @ObservationIgnored private var processRefreshing = false
    @ObservationIgnored private var processRefreshAgain = false
    /// The stored chat has process steps the gateway hasn't been asked about yet.
    @ObservationIgnored private var needsProcessList = false
    /// Background prompts (`/bg`) by task id, for their result cards.
    @ObservationIgnored private var backgroundPrompts: [String: String] = [:]
    /// Finished background prompts by notice id: what was asked and the full answer.
    private(set) var backgroundResults: [String: (prompt: String, answer: String)] = [:]

    /// Terminal output not yet shown: chunks arrive tens of times a second, the Terminal redraws
    /// for them at most ten.
    @ObservationIgnored private var pendingOutput: [String: String] = [:]
    @ObservationIgnored private var outputFlush: Task<Void, Never>?

    private func flushOutput() {
        outputFlush?.cancel()
        outputFlush = nil
        guard !pendingOutput.isEmpty else { return }
        let pending = pendingOutput
        pendingOutput = [:]
        var tracker = processTracker
        for (id, text) in pending { tracker.receiveOutput(text, for: id) }
        processTracker = tracker
        publishProcesses()
        for id in pending.keys { inspector.processOutput(id) }
    }

    /// What the running turn sends besides its text: skills, or the model-facing message a
    /// command produced.
    @ObservationIgnored private var turnSkills: [String] = []
    @ObservationIgnored private var turnPrompt: String?
    /// What the turn's message was made of, kept with it once the gateway has it.
    @ObservationIgnored private var turnParts: MessageParts?
    /// The turn being sent was spoken in Talk (`docs/voice.md` §4.1).
    @ObservationIgnored private var turnVoice: VoiceTurn?
    /// `nil` means the gateway's configured default model.
    var model: ModelSelection?
    var reasoningEffort: ReasoningEffort?

    /// The levels Think offers for this chat's model: Off plus what the model declares, or the
    /// whole ladder (docs/sessions-and-models.md §4).
    var offeredEfforts: [ReasoningEffort] {
        ReasoningEffort.offered(declared: workspace?.modelOptions?.declaredEfforts(for: model))
    }

    /// The level Hermes runs for this chat: the one asked for, brought down to the nearest
    /// level the model declares, as Hermes does.
    var effectiveEffort: ReasoningEffort? {
        reasoningEffort?.clamped(to: workspace?.modelOptions?.declaredEfforts(for: model))
    }
    /// Hermes asked before switching to an expensive model (`confirm_required`): the chat keeps its
    /// model until the person confirms.
    var modelConfirmation: ModelConfirmation?
    /// /restart waiting on its warning while replies run on the gateway (`alertRestartRunning`).
    var pendingRestart: PendingRestart?

    struct ModelConfirmation: Identifiable, Equatable {
        let selection: ModelSelection
        let message: String
        var targetBotName: String? = nil
        var savedBotEffort: ReasoningEffort? = nil
        var confirmToken: String? = nil
        var id: String { "\(targetBotName ?? "")|\(selection.model)|\(selection.provider)" }
    }

    /// The exact model and provider that ran the most recent turn in this chat, used to scope
    /// `usage.contextMax` to the reporting provider when two providers share a model ID.
    private(set) var lastTurnModelSelection: ModelSelection?

    /// Where this chat starts (Run In, `docs/projects.md` §3); `nil` follows the active project.
    var placement: ChatPlacement?
    /// Where the gateway says the chat runs (`session.info`): folder, branch and project.
    private(set) var liveWorkspace: LiveWorkspace?
    /// A transient problem shown above the composer (`ProblemBanner`, `docs/errors.md` §8).
    var banner: Problem?
    /// What the banner's Try Again does when it isn't sending the draft again: an answer, a
    /// setting or a command that didn't go (`docs/errors.md` §8.4-§8.6). Kept only while that
    /// banner shows.
    @ObservationIgnored private var bannerRetry: (problem: Problem, again: @MainActor () -> Void)?

    /// Shows `problem` on the banner; `retry` is what its Try Again does.
    func showBanner(_ problem: Problem, retry: (@MainActor () -> Void)? = nil) {
        banner = problem
        bannerRetry = retry.map { (problem, $0) }
    }

    /// Runs the banner's own Try Again, if it has one, and clears the banner. False when Try Again
    /// should send the draft again instead.
    func retryBanner() -> Bool {
        guard let retry = bannerRetry, retry.problem == banner else { return false }
        banner = nil
        bannerRetry = nil
        retry.again()
        return true
    }

    // MARK: Sending while Hermes works (docs/follow-ups.md)

    /// This message's mode, picked on the chip; `nil` uses the default from Settings. It applies
    /// to one message: sending resets it.
    var followUpPick: FollowUpMode?

    /// Messages waiting for the turn to end (Send Next), oldest first. Kept on the device per chat.
    private(set) var queue: [QueuedFollowUp] = [] {
        didSet {
            // Undo ends with the next change to the queue (`UpNextRemoval`, docs/follow-ups.md §4b).
            if let removedQueued, !removedQueued.holds(in: queue) { endRemovedQueued() }
            // Once a new chat took this one's place, the Bot's kept queue is that chat's.
            guard queue != oldValue, !hasLetGo, let queueKey else { return }
            FollowUpQueueStore.save(queue, key: queueKey)
        }
    }

    /// Messages the gateway holds itself (with images or files, a fall-back while it compacts, one it
    /// queued behind a turn this device hadn't seen): shown in the tray, read-only, until it sends
    /// them. Each keeps the whole message, so one Stop clears from Hermes's queue comes back whole.
    private(set) var gatewayHeld = GatewayHeldQueue<QueuedFollowUp>()

    /// The tray's lines for what the gateway holds.
    var gatewayQueued: [String] { gatewayHeld.lines }

    /// The API server holds this chat's run behind another turn (`watchQueuedRun`): it hasn't
    /// started, so the turn waits rather than thinks.
    private(set) var runWaitsInQueue = false
    @ObservationIgnored private var queuedRunWatch: Task<Void, Never>?
    /// The questions the running `/v1/runs` turn asks, on cards like a socket chat's
    /// (`RunQuestions`, `docs/quick-actions.md` §3), and the read of its status that finds one
    /// its events didn't carry (`watchRunStatus`).
    @ObservationIgnored private var runQuestions = RunQuestions()
    /// How the running `/v1/runs` turn's approval cards end (`RunApprovals`, `approval.settled`).
    @ObservationIgnored private var runApprovals = RunApprovals()
    /// The approvals and questions Hermes Agent 0.23 asks as session events (`approval.request`,
    /// `clarify.request`) rather than as server requests, answered with `approval.respond` and
    /// `clarify.respond` (`SessionPrompts`, `docs/chat.md` §2).
    @ObservationIgnored private var sessionPrompts = SessionPrompts()
    @ObservationIgnored private var runStatusWatch: Task<Void, Never>?
    @ObservationIgnored private var lastRunEventAt = Date.distantPast
    /// Gives back what Stop cleared from Hermes's queue once the stopped turn settled.
    @ObservationIgnored private var stopGiveBack: Task<Void, Never>?
    /// Gives back what Hermes dropped from its queue while the app was away, once an attach found it.
    @ObservationIgnored private var droppedGiveBack: Task<Void, Never>?
    /// Marks steers whose answer was lost as having had no word after 30 seconds, by steer id.
    @ObservationIgnored private var steerNoWord: [String: Task<Void, Never>] = [:]
    /// Adds the cause to an answer's "goes when it's back" line after two minutes, by request id.
    @ObservationIgnored private var queuedCause: [String: Task<Void, Never>] = [:]

    /// How many of this chat's messages wait in the gateway's own queue, behind work the gateway
    /// runs in this chat (`session.info` `pending_submissions`), for the tray to say so.
    private(set) var waitingOnGateway = 0

    /// Mid-turn messages and what became of them: steers (waiting, read, carried over, missed),
    /// redirects and background runs.
    private(set) var followUps: [FollowUpRecord] = []

    /// The work of the running turn before a redirect, the mark where it changed course, and the
    /// redirect itself; or the notice a turn Hermes started by itself answers, until the chat has
    /// it (`adopt`). The stored transcript replaces them when the turn ends.
    private(set) var redirectedParts: [TranscriptItem] = [] { didSet { rowsVersion &+= 1 } }

    /// The queued message being edited in the field, as it was. Its row stays in its place in Up
    /// Next, marked Editing, and the queue never sends it until the edit ends
    /// (`docs/follow-ups.md` §4b).
    private(set) var editingQueued: EditingQueued?

    struct EditingQueued: Equatable {
        let original: QueuedFollowUp
    }

    /// The message just removed from Up Next, while its place offers Undo: for
    /// `UpNext.undoWindow`, or until the queue changes (`docs/follow-ups.md` §4b).
    private(set) var removedQueued: UpNextRemoval<QueuedFollowUp>?
    @ObservationIgnored private var removedQueuedExpiry: Task<Void, Never>?

    /// What the gateway holds for the next turn, read-only in the tray ("on Studio Mac").
    var gatewayName: String {
        workspace?.bot.name ?? "Hermes"
    }

    /// What a problem in this chat names (`docs/errors.md` §2): the gateway, or Bot Mode's
    /// backend, by the gateway's name, on this device.
    func problemContext(_ place: Problem.Context.Place = .gateway) -> Problem.Context {
        guard let bot = workspace?.bot else { return Problem.Context(place: place, name: gatewayName, device: Self.device) }
        if place == .backend, let link = bot.backend {
            var context = Problem.Context(link.url, place: .backend, name: bot.name, device: Self.device)
            context.signIn = link.signIn
            return context
        }
        return Problem.Context(bot.baseURL, place: place, name: bot.name, device: Self.device)
    }

    /// An error from this chat as the row the person reads: Hermes's refusals keep Hermes's words,
    /// the app's own sentences their own rows (`docs/errors.md` §8).
    func problem(_ error: any Error, _ place: Problem.Context.Place = .gateway) -> Problem {
        Problem.chat(error, in: problemContext(place))
    }

    /// Where Check Again walks the connection for a problem from `place`, with this gateway's
    /// probes (`docs/errors.md` §3.1); nil without a gateway.
    func connectionCheck(_ place: Problem.Context.Place) -> (url: URL, environment: ConnectionCheck.Environment)? {
        guard let workspace else { return nil }
        let bot = workspace.bot
        if place == .backend {
            guard let link = bot.backend, let roster = workspace.roster else { return nil }
            return (link.url, .backend(roster.backendClient, signsIn: workspace.app?.backendCredential(for: bot) != nil))
        }
        return (bot.baseURL, .gateway(bot.baseURL, apiKey: workspace.app?.apiKey(for: bot)))
    }

    /// iPhone, iPad or Mac, for the words that name this device.
    private static var device: ClientApp.Device {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #endif
    }

    /// How stored messages were sent (the queue, a redirect, a steer sent after the reply), by row.
    @ObservationIgnored private var userCaptions: [String: FollowUpCaption] = [:]
    /// Captions for messages not stored yet, by their text (matched when the transcript reloads).
    @ObservationIgnored private var captionsByText: [String: FollowUpCaption] = [:]
    /// Stop was pressed: the queue waits for a Send instead of draining.
    private(set) var queuePaused = false
    /// Something was queued after Stop, with Send: the person wants it sent once the stopped
    /// turn ends, so the queue doesn't wait (`docs/chat.md` §4b).
    @ObservationIgnored private var sendsAfterStop = false
    /// Resume was tapped while the stopped turn still held the chat: its rule runs when it ends.
    @ObservationIgnored private var resumesAfterStop = false
    /// Hermes refused a message because another of its processes holds this chat (`waitForChat`):
    /// Up Next waits for it, and says so.
    private(set) var waitsForChat = false
    /// What holds the chat while a message waits for it, in words for Up Next: a Bot answering
    /// another Bot, a routine's follow-up, or a terminal (`ChatHolder`).
    private(set) var chatHolder: ChatHolder?
    /// A refusal the app can't wait out, above the composer (`refusalRow`): Hermes's words and
    /// the one action that can help. Never red (`docs/chat.md` §4d).
    var refusedNotice: RefusedNotice?

    /// What Up Next says it waits for, in its header (`UpNextWait`, `docs/follow-ups.md` §4).
    var upNextWait: UpNextWait {
        UpNextWait.of(isEditing: editingQueued != nil, paused: queuePaused && !queue.isEmpty, waitsForChat: waitsForChat,
                      turnHoldsChat: isWorking || isFinishing || isBotTurnOpen || isStopping, reachable: isReachable,
                      heldOnGateway: !gatewayHeld.isEmpty || waitingOnGateway > 0, allHeld: !queue.isEmpty && queue.allSatisfy(\.isHeld))
    }

    /// Hermes's refusal behind `chatHolder`, until a message goes.
    @ObservationIgnored private var chatHold: ChatHold?
    @ObservationIgnored private var chatWaitRetry: Task<Void, Never>?
    @ObservationIgnored private var chatWaitAttempts = 0
    /// The stored chat stopped mid-turn at the last look (`watchMidTurn`).
    @ObservationIgnored private var wasMidTurn = false
    /// Its last turn runs where no events reach the app (`TranscriptBuilder.markMidTurn`): another
    /// Bot's message being answered, or a turn whose stored rows stop mid-work. The jump pill
    /// follows it as it follows a live turn.
    private(set) var runsElsewhere = false
    /// Steers waiting when a step finished. Hermes has no event for a steer being read: it goes
    /// in with the result of the step that was running, so the next step after it means they were.
    @ObservationIgnored private var armedSteers: [String] = []
    /// What the gateway is about to send as a turn of its own (a steer it carried over, a message
    /// it queued), so that turn shows the message as it starts.
    @ObservationIgnored private var expectedFromGateway: [ExpectedGatewayTurn] = []
    @ObservationIgnored private var carryOverTimeout: Task<Void, Never>?
    /// The draft set aside while a queued message is edited in the field, attachments and skills
    /// included.
    @ObservationIgnored private var stashedDraft: ComposerDraft<ImageAttachment, FileAttachment>?

    /// Side answers (Ask Aside), shown apart from the turn and not part of the history.
    private(set) var asides: [Aside] = []

    // Requests (docs/quick-actions.md)

    /// What Hermes is waiting on besides approvals, oldest first; one card shows at a time.
    private(set) var requests: [HermesRequest] = [] {
        didSet {
            if requests.isEmpty != oldValue.isEmpty { workspace?.activity.conversationChanged() }
            // A card's steps go with it.
            if clarifySteps.keys.contains(where: { id in !requests.contains { $0.id == id } }) {
                clarifySteps = clarifySteps.filter { id, _ in requests.contains { $0.id == id } }
            }
            #if HERMES_PUSH
            PushCenter.shared.conversation(self, requests: requests, old: oldValue)
            #endif
        }
    }
    /// Where each card of several questions is (step, answers, picks), by request id: the card
    /// and the composer answer the same step (`composerAnswerStep`, `docs/quick-actions.md` §7).
    var clarifySteps: [String: ClarifySteps] = [:]
    /// The question a picture, a file, a quote or a command was last sent past, by id
    /// (`needsYouDockWords` stays until the draft is words alone).
    var sentWithoutAnswering: String?
    /// Approvals behind the one on the card (several commands at once).
    private(set) var waitingApprovals: [ApprovalRequest] = []
    /// The waiting item the person stepped to in the dock (`WaitingItem.id`); the first when it's gone.
    var shownWaitingID: String?
    /// Live states from `connection.update`, by op id then target name.
    private(set) var connectionStates: [String: [String: String]] = [:]
    /// "Allow everything in this chat" (the gateway's session `yolo`).
    private(set) var allowsEverything = false
    /// What was allowed in this chat from approval cards, for the permissions sheet.
    private(set) var sessionGrants: [String] = []
    /// Answers given to Hermes's requests over the socket, by request id, until an attach shows
    /// Hermes has them (`AnswerLedger`, `docs/quick-actions.md` §3).
    @ObservationIgnored private var answers = AnswerLedger()

    struct Aside: Identifiable, Equatable {
        let id: String
        var question: String
        var answer: String?
    }

    /// Whole-message skills cannot steer, redirect, ask aside, or run in background mid-turn;
    /// while a turn runs with skills attached, every send routes as Send Next so skills are kept.
    var skillsForceSendNext: Bool {
        !skills.isEmpty && (isWorking || canQueue)
    }

    /// The modes this chat's transport can do: all five over the gateway protocol; the API server
    /// can steer a run and the app can hold a message. Whole-message skills while busy lock to
    /// Send Next until the skills are removed.
    var availableFollowUpModes: [FollowUpMode] {
        if skillsForceSendNext { return [.sendNext] }
        return usesGateway ? FollowUpMode.allCases : [.steer, .sendNext]
    }

    /// What Send does with the text while a turn runs.
    var followUpMode: FollowUpMode {
        // Whole-message skills always route as Send Next while a turn runs; `followUpPick` stays
        // untouched so removing the last skill restores the person's prior pick.
        if skillsForceSendNext { return .sendNext }
        // A queued message being edited goes back in the queue unless another mode is picked.
        if editingQueued != nil { return isWorking ? followUpPick ?? .sendNext : .sendNext }
        // A turn that can't take a note: what's typed waits for it in Up Next.
        if canQueue { return .sendNext }
        // An approval in front, or a picture or a file while Hermes asks: it goes next unless
        // another mode is picked (`composerNotAnswer`).
        if followUpPick == nil, composerRoute.sendsNext { return .sendNext }
        let mode = followUpPick ?? FollowUpMode.preferredDefault
        return availableFollowUpModes.contains(mode) ? mode : (availableFollowUpModes.contains(.steer) ? .steer : .sendNext)
    }

    /// What Send does with what's in the field now (`ComposerSend`, `docs/chat.md` §4b): send,
    /// steer the running turn, queue it behind a turn that can't take it, or send the first
    /// queued message. Never nothing while there's something to send.
    var sendAction: ComposerSend? {
        // Skills go with a new turn; a running one can't be steered with them alone.
        let hasContent = hasDraftText || !attachments.isEmpty || !files.isEmpty || (!skills.isEmpty && !isWorking)
        return ComposerSend.decide(ComposerSend.State(
            hasContent: hasContent, hasQueued: !queue.isEmpty && editingQueued == nil, isWorking: isWorking,
            isStopping: isStopping, isFinishing: isFinishing, isTurnOpen: isBotTurnOpen,
            steersHelper: canSteerHelper, isReachable: isReachable, answersRequest: composerRoute.answers && hasDraftText,
            isStartingFresh: holdsForFreshStart
        ))
    }

    /// This Bot's chat is being archived for a fresh start, or a new one took its place: nothing is
    /// sent here, and what would be waits in Up Next for the new chat (`FreshStart`,
    /// `docs/bots-groups-skills.md` §1.5).
    private var holdsForFreshStart: Bool {
        guard let botName else { return false }
        return FreshStart.holdsSends(isArchiving: roster?.isStartingFresh(botName) == true, isOtherChat: isOtherBotChat, hasLetGo: hasLetGo)
    }

    /// A new chat took this one's place after Archive and Start Fresh (`pickUp(from:)`).
    @ObservationIgnored private var hasLetGo = false

    /// Something typed while a turn runs can go out now.
    var canSendFollowUp: Bool {
        sendAction == .steer && draftCommand == nil
    }

    /// A turn holds the chat and can't take what's typed (it runs elsewhere, it's finishing or
    /// stopping): Send puts it in Up Next, and it goes when the turn ends.
    var canQueue: Bool {
        sendAction == .queue && draftCommand == nil
    }

    /// What's typed answers the question on show, by its id (`composerRoute`).
    var canAnswer: Bool {
        sendAction == .answer && draftCommand == nil
    }

    /// With the field empty and nothing running, Send sends the first queued message.
    var canSendQueued: Bool {
        sendAction == .sendQueued
    }

    /// The caption of a stored message that was sent mid-turn (queue, redirect, carried-over steer).
    func caption(for entry: UserEntry) -> FollowUpCaption? {
        userCaptions[entry.id] ?? userCaptions[displayID(for: .user(entry))]
    }

    /// Where this chat's queue is kept: a new chat's under its key on the device until Hermes makes it.
    private var queueKey: String? {
        if let botStoreKey { return botStoreKey }
        return stableKey ?? waitingChat?.key
    }

    /// The gateway was removed: what this chat kept on the device goes too (how sent messages
    /// were made, the goal, messages waiting to send).
    func forgetLocalData() {
        if let stableKey {
            UserDefaults.standard.removeObject(forKey: "parts.\(stableKey)")
            UserDefaults.standard.removeObject(forKey: "goal.\(stableKey)")
        }
        keptTurn = KeptTurn()
        if let queueKey {
            FollowUpQueueStore.save([], key: queueKey)
            FollowUpQueueStore.saveOutbox([], key: queueKey)
        }
        waitingChat = nil
    }

    /// The gateway or API server is there to send to.
    private var isReachable: Bool {
        isBotChat ? roster?.isConnected == true : (usesGateway ? gatewayRoster?.isConnected == true : workspace?.client != nil)
    }

    /// What Send would send: the command and its argument, or skills and the text with its pills.
    var draftParts: MessageParts {
        if let draftCommand {
            return MessageParts(command: MessageParts.Command(name: draftCommand, argument: draft))
        }
        return MessageParts(body: draft, references: draftReferences, skills: skills).trimmed()
    }

    /// Command mode waits for the argument before Send turns on (`composerCommand`); one that
    /// only waits for Send (`/update`) is ready at once.
    var canSendCommand: Bool {
        guard let draftCommand else { return false }
        let waitsOnlyForSend = SlashCommands.known(draftCommand)?.confirmsOnSend == true
        guard waitsOnlyForSend || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !holdsForFreshStart else { return false }
        if isBotChat { return roster?.isConnected == true }
        return usesGateway || workspace?.client != nil
    }

    @ObservationIgnored private(set) weak var workspace: BotWorkspace?
    /// Bot Mode: the Bot whose forever "Bot Chat" this is. `nil` for gateway sessions.
    let botName: String?
    @ObservationIgnored private(set) weak var roster: BotRoster?
    /// The Bot Chat's id on the backend socket; a new one comes with every resume.
    @ObservationIgnored private(set) var runtimeSessionID: String? {
        didSet { if runtimeSessionID != oldValue { Self.runtimeSessionMoves &+= 1 } }
    }
    /// Counts every chat's `runtimeSessionID` change, so a socket's dispatch index
    /// (`BotRoster.receivers`) knows when it has to be built again.
    private(set) static var runtimeSessionMoves = 0
    @ObservationIgnored private var botTurnDone: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var settleFallback: Task<Void, Never>?
    /// Settling only counts once Hermes has taken our prompt (creating a chat settles too, and so
    /// does building its agent: `TurnSettleGate`).
    @ObservationIgnored private var turnGate = TurnSettleGate()
    /// Which of Hermes's executions the turn on screen is, so Stop names that one (`ExecutionFence`).
    @ObservationIgnored private var executionFence = ExecutionFence()
    /// Counts the Bot socket's reconnects, so a Stop answered before one gives up instead of acting
    /// on the turn it re-attached, which keeps its id (`stopBotTurn`).
    @ObservationIgnored private var reconnectGeneration = 0
    /// A turn the backend started on its own (a routine, another device, a Bot's message).
    @ObservationIgnored private var isRemoteTurn = false
    @ObservationIgnored private var seenActivity: Date?
    /// The Bot Chat's message count and preview as the roster last showed them; `nil` after our own turn.
    @ObservationIgnored private var seenChat: BotChatMark?
    /// A Bot Chat turn is open on the backend until it settles; nothing new can start.
    private(set) var isBotTurnOpen = false {
        didSet {
            guard isBotTurnOpen != oldValue else { return }
            if isBotTurnOpen { botTurnGeneration &+= 1 }
            watchStuckTurn()
        }
    }
    /// Which opening of `isBotTurnOpen` this is: a turn's end clears only its own, never one a
    /// stuck-turn settle let start meanwhile (`finishBotTurn`).
    @ObservationIgnored private var botTurnGeneration = 0
    /// Asks the gateway about a turn flag that holds the chat with nothing streaming
    /// (`watchStuckTurn`).
    @ObservationIgnored private var stuckTurnWatch: Task<Void, Never>?
    /// When this chat last heard from the gateway's socket: a turn working there that hears
    /// nothing for a while reads the stored chat (`watchQuietTurn`, `QuietTurn`).
    @ObservationIgnored private var heardAt = Date.now
    /// Reads the stored chat while a turn works over the socket and nothing is heard (`QuietTurn`).
    @ObservationIgnored private var quietTurnWatch: Task<Void, Never>?
    /// When the quiet-turn watch last asked whether the turn runs (`QuietTurn.asksRunning`).
    @ObservationIgnored private var runningAskedAt: Date?
    /// The newest stored row this chat held when this device sent the turn now working: its rows
    /// all come after it (`QuietTurn.verdict`). Nil for a turn started elsewhere.
    @ObservationIgnored private var heldAtSend: Int?
    /// The `prompt.submit` waiting for its answer, which the stored chat may answer first
    /// (`submitWatched`).
    @ObservationIgnored private var submitRace: (id: UUID, continuation: CheckedContinuation<JSONValue?, any Error>)?
    /// Events that arrive while catching up after a reconnect wait here.
    @ObservationIgnored private var catchUpBuffer: [GatewayEvent]?
    /// What Hermes sends for the next turn while this device still finishes the last one waits
    /// here (`NextTurnHold`, `releaseNextTurn`).
    @ObservationIgnored private var nextTurn = NextTurnHold<NextTurnItem>()
    /// Hermes's model switches across this chat's turns: a fallback shows once per switch, a
    /// restore never (`docs/chat.md` §2, "Model switches").
    @ObservationIgnored private var modelSwitches = ModelSwitchNotes()
    /// Whether the chat takes the model Hermes reports for its session: one picked on another
    /// device (`docs/sessions-and-models.md` §4).
    @ObservationIgnored private var modelFollow = ChatModelFollow()
    /// A stuck turn's settle reloads the chat and sends Up Next itself, once the messages the stored
    /// chat already has are held (`settleStuckTurn`): the load doesn't send them first.
    @ObservationIgnored private var checksQueueAfterLoad = false
    enum NextTurnItem {
        case event(GatewayEvent)
        case approval(ApprovalRequest)
    }
    /// The re-attach after a reconnect, and the runtime id it can replay missed events from.
    @ObservationIgnored private var reattachTask: Task<Void, Never>?
    /// A pending check of which requests Hermes still waits on (`RequestSync`).
    @ObservationIgnored private var requestSyncTask: Task<Void, Never>?
    /// Fetching the chat again until it shows how a turn it lost track of ended (`recoverSoon`).
    @ObservationIgnored private var recoveryTask: Task<Void, Never>?
    /// Reading the stored chat for the steps a replay with a hole missed (`takeStoredSteps`).
    @ObservationIgnored private var storedStepsTask: Task<Void, Never>?
    /// A send whose answer was lost is being looked into (`arrival`): it re-attaches the chat
    /// itself, and the socket coming back leaves the turn to it.
    @ObservationIgnored private var confirmingSend = false
    @ObservationIgnored private var replayRuntime: String?
    /// The newest event applied for the current runtime id and the replay epoch it counts in
    /// (`ReplayCursor`): seqs only grow within an epoch.
    @ObservationIgnored private var replayCursor = ReplayCursor()
    @ObservationIgnored private var turnTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    /// Which folds are open in this chat (`DisclosureState`), kept here so a row's view can come
    /// and go without closing or opening them.
    @ObservationIgnored let disclosures = DisclosureState()
    /// Looking for what an opened notification announced (`notificationOpened`).
    @ObservationIgnored private var notifiedCatchUp: Task<Void, Never>?
    /// A load Hermes was too slow for, asked again (`retriesQuietly`).
    @ObservationIgnored private var quietRetry: Task<Void, Never>?
    @ObservationIgnored private var quietRetries = 0
    @ObservationIgnored private var lastUserText = ""
    @ObservationIgnored private var lastUserImages: [ImageAttachment] = []
    @ObservationIgnored private var lastUserFiles: [FileAttachment] = []
    /// The last turn ended without reaching the server; reload when we can.
    @ObservationIgnored private var needsReconcile = false
    /// False when the turn's fate on the gateway is unknown, so a retry could run it twice.
    @ObservationIgnored private var failureIsRetryable = true
    /// The row a turn the app ended itself shows (`fail(_:)`); a run Hermes failed gets
    /// `run.failed` with Hermes's words (`docs/chat.md` §2).
    @ObservationIgnored private var failureProblem: Problem?
    @ObservationIgnored private var userImages: [String: [ImageAttachment]] = [:]
    @ObservationIgnored private let backgroundActivity = BackgroundActivity()
    @ObservationIgnored private var subscription: Task<Void, any Error>?
    @ObservationIgnored private var backoff: Task<Void, any Error>?
    @ObservationIgnored private var skipBackoff = false
    /// The turn in flight runs over the gateway socket (decided when it starts).
    @ObservationIgnored private var turnUsesGateway = false

    init(workspace: BotWorkspace, session: HermesSession? = nil) {
        self.workspace = workspace
        self.botName = nil
        self.sessionID = session?.id
        self.stableKey = session?.stableID
        self.model = workspace.preferredModel
        self.reasoningEffort = workspace.preferredEffort
        if let key = session?.stableID {
            goal = UserDefaults.standard.string(forKey: "goal.\(key)")
            queue = FollowUpQueueStore.load(key: key)
            keptFromBefore = FollowUpQueueStore.loadOutbox(key: key)
        }
        // The chat's own model, not the one this device last picked for new chats.
        sessionRowReported(model: session?.model)
    }

    /// A new chat whose first message waited when the app last ran and never left
    /// (`WaitingChat.Resume.send`): it goes again as it was (`sendWaiting`).
    init(workspace: BotWorkspace, waiting: WaitingChat, queue: [QueuedFollowUp]) {
        self.workspace = workspace
        self.botName = nil
        self.model = waiting.model ?? workspace.preferredModel
        self.reasoningEffort = waiting.effort ?? workspace.preferredEffort
        self.placement = waiting.projectID.map { workspace.projects.placement(in: $0) }
        self.waitingChat = waiting
        self.queue = queue
        self.keptFromRelaunch = true
    }

    /// A Bot's Bot Chat, served by the Hermes backend.
    init(roster: BotRoster, botName: String, workspace: BotWorkspace?) {
        self.workspace = workspace
        self.roster = roster
        self.botName = botName
        self.stableKey = "bot:\(botName)"
        self.reasoningEffort = workspace.flatMap { BotModelDefaults.effort(gateway: $0.bot.id, bot: botName) }
        self.goal = UserDefaults.standard.string(forKey: "goal.bot:\(botName)")
        self.queue = FollowUpQueueStore.load(key: "bot-\(roster.botID.uuidString)-\(botName)")
        self.keptFromBefore = FollowUpQueueStore.loadOutbox(key: "bot-\(roster.botID.uuidString)-\(botName)")
    }

    /// Sent from elsewhere and never opened (setup's About You): nothing in it asks for
    /// notifications.
    var sentInBackground = false
    /// Setup's About You may save one memory without asking, during its first turn only.
    @ObservationIgnored var savesOneMemory = false
    @ObservationIgnored private var firstTurnStarted = false

    var isBotChat: Bool { botName != nil }

    /// One of the Bot's other chats (`docs/bots-groups-skills.md` §1.2b), not its Bot Chat: a
    /// stored chat, or a new one Hermes makes on the first send. It runs over the Bot's socket like
    /// the Bot Chat, but never looks for or makes the Bot Chat.
    private(set) var isOtherBotChat = false

    /// One of the Bot's other chats: `chatID` is its stored id, `nil` for a new chat.
    convenience init(roster: BotRoster, botName: String, chatID: String?, workspace: BotWorkspace?) {
        self.init(roster: roster, botName: botName, workspace: workspace)
        isOtherBotChat = true
        sessionID = chatID
        let key = BotChats.key(botName, chatID: chatID)
        stableKey = key
        goal = UserDefaults.standard.string(forKey: "goal.\(key)")
        queue = FollowUpQueueStore.load(key: "bot-\(roster.botID.uuidString)-\(key)")
        keptFromBefore = FollowUpQueueStore.loadOutbox(key: "bot-\(roster.botID.uuidString)-\(key)")
    }

    /// Where a Bot's chat keeps its queue and transcript on the device: the Bot Chat under the
    /// Bot's name, another chat under its own key.
    private var botStoreKey: String? {
        guard let botName, let roster else { return nil }
        if isOtherBotChat, let stableKey { return "bot-\(roster.botID.uuidString)-\(stableKey)" }
        return "bot-\(roster.botID.uuidString)-\(botName)"
    }

    /// Lets go of this chat's live session on the gateway, so Hermes can delete the chat (it
    /// refuses while any session holds it). Waits for any pending attach to apply its state first,
    /// and closes/detaches only when idle.
    func letGoOfSession() async {
        await pendingAttachment.waitIfPending()
        guard !isWorking, !isFinishing, !isEvicted, let roster = gatewayRoster, let runtime = runtimeSessionID else { return }
        if (try? await roster.sessionAuthority()) == true {
            if let subscription = attachedSubscriptionID {
                _ = try? await roster.request("session.detach", SessionMutation.detachParams(
                    sessionID: runtime, subscriptionID: subscription, profile: gatewayProfile))
            }
        } else {
            _ = try? await CheckpointsClient { method, params in try await roster.request(method, params) }.closeSession(sessionID: runtime)
        }
        runtimeSessionID = nil
        attachedSubscriptionID = nil
    }

    /// Evicts this idle chat from cache: stops its local work and hands back its gateway attachment
    /// so `BotRoster` can release it without race. Models with a pending `session.resume` are
    /// protected by `cacheEligibility.hasPendingAttachment` until their reply is applied.
    func markEvictedForCache() -> (runtime: String?, subscription: String?, profile: String?) {
        isEvicted = true
        let handoff = (runtimeSessionID, attachedSubscriptionID, gatewayProfile)
        runtimeSessionID = nil
        attachedSubscriptionID = nil
        cancelAll()
        return handoff
    }

    // MARK: - Transport

    /// The socket that carries this chat over the gateway protocol: the Bot's roster, or for a
    /// normal chat the gateway's Bot Mode backend (`nil` without one).
    private var gatewayRoster: BotRoster? { roster ?? workspace?.roster }
    /// The socket helper calls go over (`HelperStore`).
    var gatewayRosterForHelpers: BotRoster? { gatewayRoster }

    // MARK: Helpers (docs/helpers.md)

    @ObservationIgnored private var helperStore: HelperStore?
    /// This chat's helpers: live teams, saved runs, notes sent to them.
    var helpers: HelperStore {
        if let helperStore { return helperStore }
        let store = HelperStore(conversation: self)
        helperStore = store
        return store
    }

    // MARK: Search (docs/search.md)

    /// A search result to land on once the chat is open: the transcript scrolls to the first
    /// message with its words (loading up to 5 older pages) and flashes it.
    var searchFocus: SearchFocus?

    /// In-chat find (⌘F): what's looked for in the loaded transcript (`nil`: the bar is closed),
    /// and which match is shown, counting from the oldest.
    var findText: String?
    var findIndex = 0

    /// Opens find with `text`, on the newest match.
    func find(_ text: String) {
        findText = text
        findIndex = max(0, findMatches.count - 1)
    }

    /// The rows that say the find text, oldest first.
    var findMatches: [TranscriptItem] {
        guard let findText else { return [] }
        return SearchFocus.rows(saying: findText, in: rows)
    }

    /// The previous or next match, wrapping around.
    func stepFind(_ step: Int) {
        let count = findMatches.count
        guard count > 0 else { return }
        findIndex = ((findIndex + step) % count + count) % count
    }

    // MARK: Inspector (docs/inspector.md)

    @ObservationIgnored private var inspectorStore: InspectorModel?
    /// Flips once something makes the Inspector, so a chat on screen that showed none looks again.
    private var madeInspector = false

    /// This chat's Inspector: its tabs and what's behind them. Made the first time something
    /// opens in it (`docs/inspector.md` §1).
    var inspector: InspectorModel {
        if let inspectorStore { return inspectorStore }
        let model = makeInspector()
        if !madeInspector { madeInspector = true }
        return model
    }

    /// The Inspector as the chat on screen shows it: the one made, or one made now when this chat
    /// kept tabs or the Bot pins some. Otherwise none, so showing or switching chats makes nothing,
    /// reads nothing and writes nothing (`docs/inspector.md` §1).
    var shownInspector: InspectorModel? {
        _ = madeInspector
        if let inspectorStore { return inspectorStore }
        guard let workspace else { return nil }
        guard !workspace.inspectorPins.tabs.isEmpty || hasSavedTabs(in: workspace) else { return nil }
        return makeInspector()
    }

    /// The last "no tabs kept" answer, so the screen's every pass doesn't decode the chat's record
    /// again. It holds until the chat's key changes or any chat writes its tabs.
    @ObservationIgnored private var noSavedTabs: (key: String?, workspaceID: UUID, generation: Int)?

    private func hasSavedTabs(in workspace: BotWorkspace) -> Bool {
        let generation = InspectorModel.savedTabsGeneration
        if let noSavedTabs, noSavedTabs.key == stableKey, noSavedTabs.workspaceID == workspace.id,
           noSavedTabs.generation == generation { return false }
        let has = InspectorModel.hasSavedTabs(chatKey: stableKey, workspaceID: workspace.id)
        noSavedTabs = has ? nil : (stableKey, workspace.id, generation)
        return has
    }

    /// The Inspector sits beside the chat (the Mac, iPad landscape), set by the chat screen and
    /// handed to the Inspector whenever it's made.
    @ObservationIgnored var inspectorIsPanel = false {
        didSet {
            guard let inspectorStore, inspectorIsPanel != oldValue else { return }
            inspectorStore.showsAsPanel = inspectorIsPanel
            inspectorStore.prefersPanel = inspectorIsPanel
        }
    }

    @ObservationIgnored private var artifactCache: (key: Int, artifacts: [Artifact])?

    /// Artifacts found in the chat's replies (`artifact-detect.ts`), each with its versions. The
    /// chat keeps them, not its Inspector, so a reply's cards need no Inspector made.
    var artifacts: [Artifact] {
        let replies: [(turnID: String, text: String, at: Date?)] = items.compactMap { item in
            guard case .assistant(let turn) = item, !turn.isWorking, !turn.answer.isEmpty else { return nil }
            return (turn.id, turn.answer, turn.finishedAt ?? turn.startedAt)
        }
        // Every reply row asks, on every pass: the key has to be cheap. `utf8.count` is O(1);
        // `count` walked every character of every reply, per row.
        var hasher = Hasher()
        for reply in replies {
            hasher.combine(reply.turnID)
            hasher.combine(reply.text.utf8.count)
        }
        let key = hasher.finalize()
        if let cache = artifactCache, cache.key == key { return cache.artifacts }
        let found = Artifact.collect(from: replies)
        artifactCache = (key, found)
        return found
    }

    private func makeInspector() -> InspectorModel {
        let pins = workspace?.inspectorPins ?? InspectorPins(workspaceID: UUID())
        let model = InspectorModel(conversation: self, pins: pins)
        model.showsAsPanel = inspectorIsPanel
        model.prefersPanel = inspectorIsPanel
        inspectorStore = model
        if let workspace { model.restore(chatKey: stableKey, workspaceID: workspace.id) }
        return model
    }

    /// The Inspector, only if this chat has made one.
    var inspectorIfLoaded: InspectorModel? { inspectorStore }

    /// This Turn's base: the commit HEAD pointed at as the turn started (`docs/inspector.md` §2.5).
    /// A chat whose Inspector isn't loaded keeps it in its saved record, so a turn makes no
    /// Inspector. A new chat has no record yet, so its Inspector holds the base until it has one.
    private func recordTurnBase() {
        if let inspectorStore {
            inspectorStore.turnStarted()
            return
        }
        guard let workspace, let stableKey else {
            inspector.turnStarted()
            return
        }
        guard let folder = workingFolder, let backend = workspace.roster?.boardClient else { return }
        let workspaceID = workspace.id
        Task { [weak self] in
            guard let sha = try? await backend.revParse(folder, ref: "HEAD") else { return }
            // The Inspector may have opened while Hermes answered; it would write over the record.
            if let inspector = self?.inspectorStore {
                inspector.turnBaseRecorded(sha)
            } else {
                InspectorModel.saveTurnBase(sha, chatKey: stableKey, workspaceID: workspaceID)
            }
        }
    }

    /// The chat's working folder on the gateway, where its Inspector's Files and Changes look and
    /// its replies' files resolve. The chat answers it, so a reply naming a file makes no Inspector.
    var workingFolder: String? {
        if let cwd = liveWorkspace?.cwd, !cwd.isEmpty { return cwd }
        if let placement {
            if let cwd = placement.cwd { return cwd }
            if let projectID = placement.projectID, let path = workspace?.projects.project(projectID)?.primaryPath { return path }
        }
        return workspace?.projects.defaultFolder
    }

    /// The Bot Screen's `display.status` as the chat on screen last read it, for the ··· menu's
    /// Open Screen (`docs/inspector.md` §2.6). The chat keeps it, not its Inspector, so asking
    /// makes no Inspector.
    private(set) var screenStatus: BotScreenStatus?

    /// The ··· menu offers Open Screen: the gateway can give the Bot a screen.
    var offersOpenScreen: Bool {
        BotScreenStatus.offersOpenScreen(screenStatus) || inspectorIfLoaded?.offersOpenScreen == true
    }

    /// Asks `display.status` for the ··· menu, as the Screen tab does for itself.
    func refreshScreenStatus() async {
        guard let roster = workspace?.roster else { return }
        let params: [String: JSONValue] = gatewayProfile.map { ["profile": .string($0)] } ?? [:]
        do {
            screenStatus = BotScreenStatus(json: try await roster.request("display.status", params, timeout: .seconds(15)))
        } catch {
            ConnectionLog.logger.error("screen status: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
        }
    }

    /// `display.status`, broadcast when a screen starts or stops on the gateway: a chat that
    /// asked reads it again, and so does its Screen tab.
    func screenStatusChanged() {
        if screenStatus != nil { Task { await refreshScreenStatus() } }
        inspectorIfLoaded?.screenStatusChanged()
    }

    /// Before a turn: with Browser set to In this app, this chat's browser registers with the
    /// gateway for the session the turn runs in, so Hermes's browser tools come here (`docs/web.md`
    /// §6); otherwise a browser this chat had is given back.
    private func prepareInAppBrowser(_ route: BrowserController.Route) async {
        guard let workspace else { return }
        // Hermes routes a chat's browser steps by its own profile's switch (`docs/web.md` §6.1).
        await workspace.inAppBrowser.prepare(profile: gatewayProfile)
        guard workspace.inAppBrowser.isOn(profile: gatewayProfile) else {
            inspectorIfLoaded?.browserIfLoaded?.detach()
            return
        }
        inspector.browser.attach(route)
    }

    /// How much of a background process's output the Terminal keeps (never logged).

    // MARK: Checkpoints (docs/checkpoints.md)

    @ObservationIgnored private var checkpointStore: CheckpointsModel?
    /// This chat's checkpoints: the undo bar, Review, Undo and the timeline.
    var checkpoints: CheckpointsModel {
        if let checkpointStore { return checkpointStore }
        let store = CheckpointsModel(conversation: self)
        checkpointStore = store
        return store
    }

    /// The socket checkpoint calls go over (`CheckpointsModel`).
    var gatewayRosterForCheckpoints: BotRoster? { gatewayRoster }

    /// After an undo, the message is back in the composer (`composerEditing`: "Undone · your
    /// message is back to edit").
    private(set) var hasUndoneMessage = false
    /// What the composer held before the undone message replaced it.
    @ObservationIgnored private var draftBeforeUndo: (text: String, references: [MessageReference])?
    /// What restores said, by notice id (`restoredNote`).
    private(set) var restoredNotes: [String: RestoredNote] = [:]
    /// /update's and /restart's cards, by command entry: the gateway job each one started
    /// (`docs/setup.md` §4.2a).
    private(set) var commandJobs: [String: GatewayJob.Ref] = [:]

    /// The job a command card follows: live while it runs, then as it ended.
    func job(forCommand id: String) -> GatewayJob? {
        commandJobs[id].flatMap { workspace?.setup.job($0) }
    }

    /// The runtime session checkpoint calls are scoped to, attaching the chat when it isn't yet.
    func runtimeForCheckpoints() async -> String? {
        if let runtimeSessionID { return runtimeSessionID }
        guard usesGateway, sessionID != nil else { return nil }
        _ = await attachGatewayChat()
        return runtimeSessionID
    }

    /// The gateway dropped turns from `userID` on (an undo or restore): take them out here, say
    /// what happened where they were, and load the stored chat again.
    func applyUndo(from userID: String?, note: RestoredNote, returning message: String?) {
        animateRows {
            if let userID, let index = items.firstIndex(where: { $0.id == userID }) {
                let gone = Set(items[index...].map(\.id))
                localItems.removeAll { gone.contains($0.item.id) }
                items.removeSubrange(index...)
            }
            let notice = Notice(id: "restored-\(UUID().uuidString)", kind: "restored", text: note.title)
            restoredNotes[notice.id] = note
            appendLocal(.notice(notice))
        }
        if let message {
            draftBeforeUndo = hasDraftText ? (draft, draftReferences) : nil
            draft = message
            hasUndoneMessage = true
        }
        reload()
    }

    /// Closes the "Undone" strip: the composer gets back what it had.
    func dismissUndoneMessage() {
        hasUndoneMessage = false
        draft = draftBeforeUndo?.text ?? ""
        draftReferences = draftBeforeUndo?.references ?? []
        draftBeforeUndo = nil
    }

    /// Ends this chat's live session on the gateway and resumes it, so Hermes builds its agent
    /// again and reads settings like `checkpoints.enabled`. The history stays. Only when idle.
    @discardableResult
    func reattachForSettings() async -> Bool {
        guard !isWorking, !isFinishing, let roster = gatewayRoster, let runtime = runtimeSessionID else { return false }
        if (try? await roster.sessionAuthority()) == true {
            // Hermes 1.0 has no `session.close`: this connection lets go of the session instead,
            // without ending the chat, and the resume below builds the agent again.
            if let subscription = attachedSubscriptionID {
                _ = try? await roster.request("session.detach", SessionMutation.detachParams(
                    sessionID: runtime, subscriptionID: subscription, profile: gatewayProfile))
            }
        } else {
            _ = try? await CheckpointsClient { method, params in try await roster.request(method, params) }.closeSession(sessionID: runtime)
        }
        runtimeSessionID = nil
        attachedSubscriptionID = nil
        return await attachGatewayChat() != nil
    }

    /// The send-mode menu is open (the chip, or ⌥Return on an iPad's keyboard).
    var showsFollowUpMenu = false

    /// The composer is writing to one helper (Steer): Send goes to it with `subagent.steer`. Only
    /// while that helper can still read a note: once it finishes or stops taking notes, the
    /// composer writes to Hermes again, so a helper long gone never holds up Send or Up Next
    /// (`docs/chat.md` §4b). The strip above the field names it and clears it with one tap.
    var helperSteerTarget: HelperSteerTarget? {
        get {
            guard let pickedHelperTarget, let helper = helpers.helper(pickedHelperTarget.helperID),
                  helper.status.isLive, helper.acceptingSteer else { return nil }
            return pickedHelperTarget
        }
        set { pickedHelperTarget = newValue }
    }
    private var pickedHelperTarget: HelperSteerTarget?

    /// A note for the helper being steered is ready to go.
    var canSteerHelper: Bool { helperSteerTarget != nil && hasDraftText }

    /// A message from elsewhere in the app (Ask Hermes to Retry, a helper's missed note): a steer
    /// into the running turn, held for after it, or a new message.
    func sendMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if holdsForFreshStart {
            waitInUpNext(QueuedFollowUp(text: trimmed))
        } else if isWorking, !isStopping, turnUsesGateway {
            steer(trimmed)
        } else if isWorking || isFinishing || isBotTurnOpen {
            queue.insert(QueuedFollowUp(text: trimmed), at: 0)
        } else {
            start(text: trimmed, images: [], files: [])
        }
    }

    /// The profile gateway calls are scoped to: the Bot, or the gateway's own profile.
    private var gatewayProfile: String? { botName ?? workspace?.bot.profileName }
    /// The profile whose config Turn On Checkpoints writes.
    var gatewayProfileForCheckpoints: String? { gatewayProfile }
    /// The backend this chat's audio goes to (the Bot's voice, Realtime), with its profile.
    var audioBackend: (client: BackendClient, profile: String?)? {
        guard let roster = gatewayRoster, roster.isConnected else { return nil }
        return (roster.backendClient, gatewayProfile)
    }

    /// New turns run over the backend's gateway protocol whenever it's connected: commands,
    /// questions, follow-ups, plans and the rest only exist there. Otherwise the API server.
    var usesGateway: Bool { isBotChat || gatewayRoster?.isConnected == true }

    /// The model and effort last applied to the gateway session, so they're set only on change.
    @ObservationIgnored private var appliedRunSettings: RunSettings?

    private struct RunSettings: Equatable {
        var model: ModelSelection?
        var effort: ReasoningEffort?
    }

    /// Forks this chat into a new session (gateway chats only).
    func branch() {
        guard !isBotChat, let workspace, let key = stableKey, let session = workspace.session(forKey: key) else { return }
        Task {
            do {
                try await workspace.fork(session)
            } catch {
                banner = problem(error)
            }
        }
    }

    // MARK: - Derived state

    /// Stored rows that took over from what was on screen while their turn ran (the message you
    /// sent, the live reply), mapped to the identity they keep. The swap then redraws those rows
    /// in place; as new rows they were laid out from scratch, which on long chats with heavy
    /// replies showed blank frames before the content came back.
    @ObservationIgnored private var rowAliases: [String: String] = [:]
    /// A turn whose stored rows weren't written yet when it ended: what was on screen, kept in its
    /// stored rows' place (`TurnPlacement`) until a later load brings them whole, then handing its
    /// identities over.
    @ObservationIgnored private var heldOver: HeldTurn?
    /// The person tapped Reload on a turn the app lost track of: the load it started settles that
    /// turn from the stored chat (`settleLostTurn`).
    @ObservationIgnored private var settlesLostTurn = false

    private struct HeldTurn {
        /// What was on screen: the person's message while it wasn't stored, then the reply.
        var shown: [TranscriptItem]
        /// The newest stored message from before the turn.
        var after: Int?
        /// The rows on screen when the turn started (`IdentityHandOver`), when this device saw it start.
        var before: Set<String>?
        /// Where Hermes said it stored the turn (`message.complete.persisted_turn`).
        var persisted: PersistedTurn?
        /// It ended without hearing how (a lost run, a re-attach that never came back): a turn
        /// running on the chat again is this one.
        var endUnheard: Bool
        /// Its steps still running when it ended unheard (`LiveTurn.cutOff`).
        var cutOff: Set<String> = []

        var reply: AssistantTurn? {
            if case .assistant(let turn)? = shown.last { turn } else { nil }
        }

        /// The stored chat holds the whole turn: by its reply's row when Hermes said which, else
        /// a reply stored after the turn's message.
        func isStored(in messages: [SessionMessage]) -> Bool {
            persisted?.isStored(in: messages) ?? TranscriptBuilder.holdsTurn(messages, after: after)
        }
    }
    /// Reading the chat again for a turn kept as still working (`awaitStoredReply`).
    @ObservationIgnored private var storedReplyWait: Task<Void, Never>?
    /// Bumped by every `rebuild`: work that awaited before applying rows checks nobody rebuilt in
    /// between with newer ones.
    @ObservationIgnored private var rowsGeneration = 0
    /// What only a live turn knew, which Hermes doesn't store: its plan, usage, models, warning and
    /// that it was stopped (by stored turn id), and each call's diff, output and risk (by call id).
    /// Put back on every rebuild (`applyOverlays`): written into the rows once, the next reload (a
    /// roster poll, a reconnect, a page) took them away again.
    @ObservationIgnored private var turnOverlays: [String: TurnOverlay] = [:]
    @ObservationIgnored private var toolOverlays: [String: ToolOverlay] = [:]
    /// Call ids in the order their overlays came: past `maxToolOverlays` the oldest go, and with
    /// them a long day's build logs.
    @ObservationIgnored private var toolOverlayOrder: [String] = []
    private static let maxToolOverlays = 300
    /// A call's output is kept to its last 64 KB (what a step shows is its end).
    private static let maxOverlayOutput = 64 * 1024

    private struct TurnOverlay {
        var plan: [PlanItem] = []
        var usage: TokenUsage?
        var models: ModelsProgress?
        var warning: String?
        var stopped = false
        /// Hermes's self-review of the reply (`ReviewNote`), which comes after it.
        var review: String?
    }

    private struct ToolOverlay {
        var diff: String?
        var output: String?
        var risk: ToolRisk?
    }

    /// Changes to the transcript's rows (a message sent, a reply settling into the stored one, a
    /// steer read, a redirect) go out as one animated transaction, so the scroll view keeps its
    /// bottom anchored along with the rows instead of jumping ahead of them.
    private func animateRows(_ change: () -> Void) {
        withAnimation(.smooth(duration: 0.36), change)
    }

    /// The cards above the composer (requests, approvals) come and go animated: they rise out of
    /// the composer and sink back into it. The change carries the animation; one the bar added
    /// itself missed changes made by a tap in the card, which then vanished in a frame.
    private func moveCards(_ change: () -> Void) {
        withAnimation(Theme.cardMotion, change)
    }

    /// The identity a row is drawn under (see `rowAliases`).
    func displayID(for item: TranscriptItem) -> String {
        rowAliases[item.id] ?? item.id
    }

    /// Nothing to show and nothing on its way: a new chat, or a Bot with no Bot Chat yet. A stored
    /// chat whose transcript is still loading isn't empty, so it doesn't get the empty layout
    /// (the centred composer) only to drop it when the messages arrive.
    var isKnownEmpty: Bool {
        guard isEmpty, sessionID == nil else { return false }
        switch loadState {
        case .loaded, .failed:
            return true
        case .idle, .loading:
            guard let botName, !isOtherBotChat else { return true } // a new chat has nothing to load
            // The gateway's own list: the device's copy can be missing a Bot Chat made since.
            return roster?.hasLiveList == true && roster?.bot(named: botName)?.canonicalSession == nil
        }
    }

    /// Everything to render, in order.
    var rows: [TranscriptItem] {
        var rows = items
        if let pendingUser { rows.append(.user(pendingUser)) }
        rows += shownTurnReceipts
        // A live notice of finished work joins the line just before it, as the stored chat folds it.
        if !redirectedParts.isEmpty { rows = TranscriptBuilder.appending(redirectedParts, to: rows) }
        if let liveTurn { rows.append(.assistant(liveTurn)) }
        return rows
    }

    /// `rows` as the transcript lists them: the running reply is there by its outline
    /// (`liveOutline`), which holds still while its words stream in. The reply's own row reads
    /// `liveTurn`, so a streamed word redraws that row and not the whole transcript.
    ///
    /// Built once per change of what it's made of (`rowsVersion`), not on every redraw of the
    /// transcript (`docs/chat.md` §3c.10). Each input is still read, so the transcript keeps
    /// observing all of them.
    var listRows: [TranscriptItem] {
        let items = items, pendingUser = pendingUser, receipts = shownTurnReceipts
        let redirectedParts = redirectedParts, liveOutline = liveOutline
        return listRowsMemo.value(for: rowsVersion) {
            var rows = items
            if let pendingUser { rows.append(.user(pendingUser)) }
            rows += receipts
            // A live notice of finished work joins the line just before it, as the stored chat folds it.
            if !redirectedParts.isEmpty { rows = TranscriptBuilder.appending(redirectedParts, to: rows) }
            if let liveOutline { rows.append(.assistant(liveOutline)) }
            return rows
        }
    }

    /// Counts every change to what `listRows` is made of, so it and what the transcript works
    /// out from it (`TranscriptView.Facts`) are built again only when the rows changed.
    @ObservationIgnored private(set) var rowsVersion = 0
    @ObservationIgnored private var listRowsMemo = Memo<Int, [TranscriptItem]>()
    /// What the transcript last worked out from the rows (`TranscriptView.Facts`).
    @ObservationIgnored var transcriptFacts = TranscriptView.Facts()

    /// The running turn's receipts as rows: an answered question shows in the reply instead
    /// (`liveTurn`), while there is one to show it in.
    private var shownTurnReceipts: [TranscriptItem] {
        // By the outline, which is there exactly while the turn is: the list doesn't redraw for
        // each streamed word (`liveRow` would observe every one).
        guard liveOutline != nil else { return turnReceipts }
        return turnReceipts.filter { if case .notice(let notice) = $0 { notice.question == nil } else { true } }
    }

    /// The questions the person answered in the running turn, for its reply.
    private var turnQuestions: [SettledQuestion] {
        turnReceipts.compactMap { if case .notice(let notice) = $0 { notice.question } else { nil } }
    }

    /// The chat had messages when it was opened (not started here): its first message gets a
    /// date line from the start, rather than one appearing above it later.
    private(set) var openedWithHistory = false

    // Mirrors of `live` that change only when their value does, so the sidebar, composer and
    // chat chrome don't re-render for every streamed token.
    private(set) var isEmpty = true
    private(set) var isWorking = false {
        didSet { if isWorking != oldValue { watchStuckTurn() } }
    }
    private(set) var pendingApproval: ApprovalRequest?
    private(set) var liveStatus: String?
    /// The running turn's plan (the Inspector's Plan).
    private(set) var livePlan: [PlanItem] = []
    /// How many files the running turn has edited (checkpoints are read again as it changes).
    private(set) var liveEditedFiles = 0
    /// The running turn's file changes, by the key its row folds by: the Changes sheet and tab
    /// follow its edits from here, not from `live`, which changes with every streamed word.
    private(set) var liveChanges: KeyedTurnChanges?
    /// The live turn's id while it runs: views that only need to know which row is live read
    /// this, not `live`, which changes with every streamed word.
    private(set) var liveTurnID: String?
    /// The running (or just finished) reply without its words: what places and keys its row in
    /// the transcript (its id, start and state) and the helpers it started. It changes as steps
    /// start and the turn ends, not with every word.
    private(set) var liveOutline: AssistantTurn? { didSet { rowsVersion &+= 1 } }
    /// What the transcript handed its rows last as what they can name (`ReferenceContext`).
    @ObservationIgnored private var lastReferences: ReferenceContext?

    /// The chat list's last line for this chat (`docs/inbox.md` §2): its rows, then what isn't
    /// stored yet, the message on its way and a reply that ended; with the activity it stands for.
    var rowLastLine: (line: LastLine?, asOf: Date) {
        var tail: [TranscriptItem] = []
        if let pendingUser { tail.append(.user(pendingUser)) }
        if let turn = liveStorage, turn.isFinished { tail.append(.assistant(turn.turn)) }
        return (LastLine.of(items, then: tail), LastLine.asOf(items, then: tail) ?? .now)
    }

    /// What `lastReferences` was built from. Reading these keeps the transcript observing them.
    private struct ReferenceInputs: Equatable {
        var workspace: ObjectIdentifier?
        var roster: ObjectIdentifier?
        var catalog: ObjectIdentifier?
        var visibleBots: [BotProfile]
        var hiddenBots: [BotProfile]
        var commands: [SlashCatalog.Entry]
        var skills: Set<String>
    }
    @ObservationIgnored private var lastReferenceInputs: ReferenceInputs?

    /// What the transcript's rows can name, built again only when the Bots, commands or skills
    /// behind it change: the transcript asks on every update (each streamed token), and building
    /// it collects every Bot's handles and every command into sets. Arrays compare by storage
    /// first, so an unchanged roster costs almost nothing to check.
    func references(in workspace: BotWorkspace?) -> ReferenceContext {
        let catalog = slashCatalog
        let roster = workspace?.roster
        let inputs = ReferenceInputs(
            workspace: workspace.map(ObjectIdentifier.init), roster: roster.map(ObjectIdentifier.init),
            catalog: catalog.map(ObjectIdentifier.init), visibleBots: roster?.visibleBots ?? [],
            hiddenBots: roster?.hiddenBots ?? [], commands: catalog?.commands ?? [], skills: catalog?.skillNames ?? []
        )
        if let lastReferences, inputs == lastReferenceInputs { return lastReferences }
        lastReferenceInputs = inputs
        return stableReferences(ReferenceContext(workspace: workspace, conversation: self, catalog: catalog))
    }

    /// `fresh`, or the equal one handed out before. The environment tells values apart by their
    /// contents, not `==`: a fresh one, its sets just rebuilt, redrew every reply that reads it.
    func stableReferences(_ fresh: ReferenceContext) -> ReferenceContext {
        if let lastReferences, lastReferences == fresh { return lastReferences }
        lastReferences = fresh
        return fresh
    }

    private func syncDerivedState() {
        let wasWorking = isWorking
        let hadApproval = pendingApproval != nil
        let finished = liveStorage?.isFinished ?? false
        if finished != lineSawFinishedTurn {
            lineSawFinishedTurn = finished
            lastLineVersion &+= 1
            if finished {
                LoadTrace.mark(stableKey, "reply ended")
                #if DEBUG
                FrameMonitor.shared.mark("reply ended")
                #endif
            }
        }
        defer {
            // The chat lists' activity line follows the turn, and their last line the chat
            // (`docs/inbox.md` §2).
            if isWorking != wasWorking || (pendingApproval != nil) != hadApproval {
                workspace?.activity.conversationChanged()
            } else if !isWorking, lastLineVersion != announcedLineVersion {
                workspace?.activity.lastLineMoved()
            }
            announcedLineVersion = lastLineVersion
        }
        let empty = items.isEmpty && pendingUser == nil && live == nil
        if empty != isEmpty { isEmpty = empty }
        let working = live.map { !$0.isFinished } ?? false
        // Not thinking before Hermes has the message (`delivery`).
        let mood: BotMood = working && deliveryNote == nil ? (live?.isUsingTool == true ? .working : .thinking) : .idle
        if mood != turnMood { turnMood = mood }
        let replying = working && live?.turn.answer.isEmpty == false
        if replying != isReplying { isReplying = replying }
        if working, isResting { isResting = false }
        if working != isWorking {
            isWorking = working
            // This Turn's base, and Hermes's ink dots going out when it's done.
            if working, usesGateway, !isBotChat { recordTurnBase() }
            if !working { inspectorStore?.turnFinished() }
            // The person's own turn slows Hermes's chat-list reads: no sign the Mac is busy
            // (`docs/connecting-and-voice.md` §3).
            (workspace ?? roster?.workspace)?.ownTurnChanged(self)
            #if HERMES_PUSH
            PushCenter.shared.conversation(self, working: working)
            #endif
        }
        let approval = live?.approval
        if savesOneMemory {
            if live != nil { firstTurnStarted = true } else if firstTurnStarted { savesOneMemory = false }
        }
        if approval != pendingApproval {
            #if HERMES_PUSH
            PushCenter.shared.conversation(self, approval: approval, replacing: pendingApproval)
            #endif
            moveCards { pendingApproval = approval }
            // Setup's About You said Save to Memory: its one save goes through without a
            // second ask nobody would see (`docs/onboarding.md` §3).
            if savesOneMemory, let approval, approval.isTitledMemorySave {
                savesOneMemory = false
                respond(to: approval, with: .once, quietly: true)
            }
        }
        let status = connectionNote ?? live?.status
        if status != liveStatus { liveStatus = status }
        let edited = live.map { TurnFileEdits.paths(in: $0.turn).count } ?? 0
        if edited != liveEditedFiles { liveEditedFiles = edited }
        let changes = live.map { KeyedTurnChanges(key: $0.turn.changesKey, changes: TurnChanges.of($0.turn)) }
        if changes != liveChanges { liveChanges = changes }
        let runningID = working ? live?.turn.id : nil
        if runningID != liveTurnID { liveTurnID = runningID }
        let outline = live?.turn.outline
        if outline != liveOutline { liveOutline = outline }
        let plan = live?.turn.plan ?? []
        if plan != livePlan { livePlan = plan }
    }

    var canSend: Bool {
        if draftCommand != nil { return canSendCommand }
        guard sendAction == .send else { return false }
        // Not the connection: a message to a busy or away Mac shows at once and waits for it
        // (`delivery`). Only a sign-in it could never get past without the person stops it.
        if isBotChat {
            guard let roster else { return false }
            if case .signInRequired = roster.state { return false }
            return true
        }
        return usesGateway || workspace?.client != nil
    }

    var supportsImages: Bool {
        usesGateway || (workspace?.capabilities?.features.sessionChatStreaming ?? false)
    }

    func images(for entry: UserEntry) -> [ImageAttachment] {
        userImages[entry.id] ?? []
    }

    // MARK: - Loading

    func loadIfNeeded() {
        LoadTrace.mark(stableKey, "loadIfNeeded state=\(loadState) client=\(workspace?.client != nil)")
        guard loadState == .idle, sessionID != nil || isBotChat else { return }
        reload()
    }

    func reload() {
        reload(attaching: true)
    }

    /// Reload on a turn the app lost track of (`turnHeaderLost`, `docs/chat.md` §2): the person
    /// asks how it ended, so this load settles it from the stored chat.
    func reloadLostTurn() {
        settlesLostTurn = true
        reload()
    }

    /// - Parameter attaching: over the gateway, attach the chat once loaded (turns started
    ///   elsewhere stream in); off for reads in the background (`readForSync`).
    func reload(attaching: Bool) {
        if isBotChat {
            reloadBotChat(attaching: attaching)
            return
        }
        LoadTrace.begin(stableKey ?? "?", "reload (client: \(workspace?.client != nil))")
        guard let sessionID, workspace?.client != nil else { return }
        loadTask?.cancel()
        let opening = items.isEmpty
        if opening { loadState = .loading }
        let token = UUID()
        fetchToken = token
        loadTask = Task {
            defer { if fetchToken == token { fetchToken = nil } }
            // What this device saw last shows at once; the gateway's copy is asked for meanwhile,
            // not once the kept one is on screen.
            let kept = opening ? await keptTranscript() : nil
            async let shown: Void = opening ? showKept(kept) : ()
            do {
                let page = try await fetchLatest(sessionID, holding: kept?.messages)
                await shown
                let transcript = try await latest(page, overKept: kept, id: sessionID)
                LoadTrace.mark(stableKey, "fetched \(transcript.messages.count) rows")
                guard !Task.isCancelled else { return }
                guard !isWorking, !isFinishing else {
                    await showHistoryUnderTurn(transcript)
                    return
                }
                await applyLoaded(transcript)
                LoadTrace.mark(stableKey, "applied \(items.count) items")
                loadState = .loaded
                settleOutbox()
                quietRetries = 0
                needsReconcile = false
                if let text = sendOnLoad {
                    sendOnLoad = nil
                    draft = text
                    send()
                }
                // The transcript now says how an uncertain turn really ended.
                settleLostTurn()
                settleUncertainTurn()
                // Over the gateway protocol, hear about turns started elsewhere and requests
                // still waiting for an answer.
                if attaching, usesGateway, runtimeSessionID == nil {
                    _ = await attachGatewayChat()
                    LoadTrace.mark(stableKey, "attached")
                }
                // Over the API server, the run this device started and never heard end says how it
                // stands, before Up Next decides whether the chat is free.
                if attaching { await askUnheardRun() }
                // Loaded and attached with nothing running (after a relaunch, a reconnect): what
                // waits in Up Next goes now, never only after a turn that may not come.
                if attaching, !checksQueueAfterLoad, !Task.isCancelled { drainQueueIfIdle(afterLoad: true) }
            } catch is CancellationError {
            } catch {
                // Offline or refused: the kept copy still goes up.
                await shown
                guard !Task.isCancelled else { return }
                if retriesQuietly(after: error) { return }
                if waitingChat != nil, case HermesError.notFound = error {
                    // A new chat whose message went out before a relaunch and that Hermes never
                    // stored: it didn't get the message, which waits in Up Next for a Send.
                    loadState = .loaded
                    settleOutbox()
                    return
                }
                if items.isEmpty {
                    loadState = .failed(.loadFailed(problem(error)))
                } else {
                    banner = problem(error)
                }
            }
        }
    }

    /// A load that failed because Hermes was slow (a proxy's 502 or 504, a timeout:
    /// `BackendClient.isSlowAnswer`), not because something's wrong: what's on screen stays,
    /// nothing turns red, and it's asked again after 5, 10, 15… up to 60 s. The status line says
    /// the Mac is busy meanwhile.
    private func retriesQuietly(after error: any Error) -> Bool {
        guard BackendClient.isSlowAnswer(error) else { return false }
        quietRetries += 1
        let wait = min(60, 5 * Double(quietRetries))
        if items.isEmpty { loadState = .loading }
        quietRetry?.cancel()
        quietRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.quietRetry = nil
            // While a turn runs, only for the history nothing shows yet (`showHistoryUnderTurn`).
            guard !self.isWorking || self.items.isEmpty, !self.isFinishing, !self.isFetching else { return }
            self.reload()
        }
        return true
    }

    /// Adopts the session's latest live id (after a compression rotation elsewhere).
    func adoptSessionID(_ id: String) {
        guard !isWorking, !isFinishing, id != sessionID else { return }
        sessionID = id
    }

    /// The newest page from the gateway, put after the earlier rows already held (when they
    /// meet; otherwise the page alone, with earlier rows still to fetch). A page that changes
    /// nothing leaves the transcript as it is: no rebuild, no redraw.
    private func apply(_ transcript: SessionTranscript) {
        guard let merged = merge(transcript) else { return }
        rebuild(from: merged)
        saveCache()
    }

    /// The page put together with the rows held (see `apply`); `nil` when nothing changed.
    private func merge(_ transcript: SessionTranscript) -> [SessionMessage]? {
        lastFetchedAt = .now
        if transcript.sessionID != sessionID {
            sessionID = transcript.sessionID
        }
        let merged = transcript.caughtUp(with: rawMessages, hasEarlier: hasEarlierMessages)
        if merged.hasEarlier != hasEarlierMessages { hasEarlierMessages = merged.hasEarlier }
        if merged.messages == rawMessages, !items.isEmpty, turnReceipts.isEmpty { return nil }
        return merged.messages
    }

    /// `apply` for a transcript being opened: the rows are folded into turns and the newest
    /// replies' Markdown parsed off the main thread, so the main thread (and the push or window
    /// animating meanwhile) only takes the result.
    private func applyLoaded(_ transcript: SessionTranscript) async {
        guard let merged = merge(transcript) else { return }
        let generation = rowsGeneration
        let built = await Self.prepare(merged, hasEarlier: hasEarlierMessages, hidesSilence: botName != nil)
        await preloadImages(for: built)
        // Nor under a turn still on screen: one whose reply is in but that hasn't handed over to
        // its stored rows yet showed twice, live and stored, and the turn's end then took its own
        // rows for history and kept the live copy too. The turn's end fetches the chat itself.
        guard !Task.isCancelled, !isWorking, !isFinishing, live == nil else { return }
        // Rebuilt meanwhile (a turn ended, a page came): those rows are at least as new, and these
        // would take them away until the next load.
        guard generation == rowsGeneration else { return }
        rebuild(from: merged, built: built)
        saveCache()
    }

    /// Off the main thread: the turns, and answers parsed into the Markdown cache: the newest
    /// (`warming` 0), or the ones that many rows before the end (a page going in above). The rows
    /// wait only for the replies nearest the end, newest first; the rest are parsed after they go
    /// in (`PrewarmOrder`, `docs/chat.md` §3c.10).
    private static func prepare(_ messages: [SessionMessage], hasEarlier: Bool, hidesSilence: Bool, warming end: Int = 0) async -> [TranscriptItem] {
        let built = await build(messages, hasEarlier: hasEarlier, hidesSilence: hidesSilence)
        let warming = PrewarmOrder.split(Self.answers(in: built.dropLast(min(end, built.count)).suffix(24)))
        await MarkdownCache.prewarm(warming.now)
        if !warming.later.isEmpty { Task(priority: .utility) { await MarkdownCache.prewarm(warming.later) } }
        return built
    }

    @concurrent private nonisolated static func build(_ messages: [SessionMessage], hasEarlier: Bool, hidesSilence: Bool) async -> [TranscriptItem] {
        let items = TranscriptBuilder.build(fromTurnStart(messages, hasEarlier: hasEarlier), hidesSilence: hidesSilence)
        // Every finished reply's artifacts lifted here: the rows and the chat's artifacts
        // (`ConversationModel.artifacts`) read them on the main thread, where a chat of long code
        // replies took hundreds of milliseconds per pass.
        for case .assistant(let turn) in items where !turn.isWorking && !turn.answer.isEmpty {
            _ = ArtifactDetector.liftingArtifacts(from: turn.answer)
        }
        return items
    }

    /// The replies' text in these rows as they're drawn (a finished one without its artifacts),
    /// for `MarkdownCache.prewarm`.
    static func answers(in items: some Sequence<TranscriptItem>) -> [String] {
        items.compactMap { item -> String? in
            guard case .assistant(let turn) = item, !turn.answer.isEmpty else { return nil }
            return turn.isWorking ? turn.answer : ArtifactDetector.liftingArtifacts(from: turn.answer).text
        }
    }

    /// Builds `items` from stored rows (or takes them `built` already).
    private func rebuild(from messages: [SessionMessage], built prebuilt: [TranscriptItem]? = nil) {
        rowsGeneration += 1
        let existing = Set(items.map(\.id))
        for index in localItems.indices {
            guard case .notice(let notice) = localItems[index].item, notice.question != nil else { continue }
            let anchor = QuestionPlacement.follow(localItems[index].after, uid: localItems[index].uid, held: localItems[index].held,
                                                  from: rawMessages, to: messages)
            localItems[index].after = anchor.after
            localItems[index].uid = anchor.uid
            localItems[index].held = anchor.held
            localItems[index].visible = anchor.visible
        }
        rawMessages = messages
        workspace?.widgets.ingest(messages: messages)
        var built = prebuilt ?? TranscriptBuilder.build(Self.fromTurnStart(messages, hasEarlier: hasEarlierMessages), hidesSilence: botName != nil)
        if sentTurns == 0, completedTurns == 0, !built.isEmpty { openedWithHistory = true }
        // A turn held on screen whose stored rows aren't whole yet: the stored rows that stop
        // partway are that turn, not another one still going somewhere else.
        let held = heldOver.flatMap { $0.isStored(in: messages) ? nil : $0 }
        // A row stored after a stopped turn's mark: it went on after all, or a later turn came.
        let kept = keptTurn.stillStopped(in: messages)
        if kept != keptTurn { keptTurn = kept }
        let midTurn = live == nil && held == nil
            && !TranscriptBuilder.settleMidTurn(&built, messages: messages, endedAt: midTurnEndedAt)
            && !TranscriptBuilder.loseMidTurn(&built, messages: messages, at: midTurnLost)
            && TranscriptBuilder.markMidTurn(&built, messages: messages)
        watchMidTurn(lastRowAt: midTurn ? messages.last?.timestamp : nil)
        // The other process's turn ended: what waited for the chat goes now.
        if wasMidTurn, !midTurn, waitsForChat { retryChat(after: 1) }
        wasMidTurn = midTurn
        if chatHold != nil { describeHold() }
        if runsElsewhere != midTurn { runsElsewhere = midTurn }
        resolveImages(in: built)
        restoreParts(in: &built)
        let lastUserID = built.last { if case .user = $0 { true } else { false } }?.id
        if !turnReceipts.isEmpty, live?.isFinished ?? true {
            // The turn is over: its receipts stay after its message, by the message's id, which
            // stays the same when older pages load.
            localItems += turnReceipts.map { item in
                if case .notice(let notice) = item, notice.question != nil {
                    return (lastUserID ?? QuestionPlacement.anchor(in: built), nil, nil, true, item)
                }
                return (lastUserID, nil, nil, true, item)
            }
            turnReceipts = []
        }
        if let stored = heldOver, !heldReceipts.isEmpty,
           let anchor = TurnPlacement.answersAnchor(userRowID: stored.persisted?.userRowID, after: stored.after, in: messages)
            ?? (held == nil ? lastUserID : nil) {
            localItems += heldReceipts.map { (anchor, nil, nil, true, $0) }
            heldReceipts = []
        }
        var merged = mergeLocalItems(into: built)
        if let held {
            // Not whole yet: what streamed in stays, in the place of the part Hermes stored, rather
            // than vanishing with this rebuild, or showing twice. The person's own message only
            // while Hermes hasn't stored it either.
            merged = TurnPlacement.place(held.shown, userRowID: held.persisted?.userRowID, after: held.after, in: merged, messages: messages)
        }
        // Overlaid before it goes in: each write to `items` works out everything derived from it.
        let rows = merged + heldReceipts
        items = overlaid(rows) ?? rows
        if let stored = heldOver, held == nil {
            heldOver = nil
            handOverIdentity(shown: stored.shown, existing: existing, before: stored.before)
            if let reply = stored.reply { carryOverExtras(from: reply, heldAs: reply.id) }
            LoadTrace.mark(stableKey ?? "?", "held turn: \(stored.shown.filter { id in items.contains { displayID(for: $0) == id.id } }.count)/\(stored.shown.count) rows kept their identity")
        }
        matchCaptions()
        linkStoredProcesses()
    }

    /// The stored rows stop mid-turn: Hermes is on it somewhere this app hears nothing from (a
    /// Bot's one-shot `hermes chat` after another Bot's message, a routine). The turn shows working
    /// (`TranscriptBuilder.markMidTurn`), and the chat is fetched again every 10 s while it shows
    /// until the reply is stored, or once the turn has gone quiet too long to be running.
    private func watchMidTurn(lastRowAt: Date?) {
        midTurnWatch?.cancel()
        midTurnWatch = nil
        guard let lastRowAt else { return }
        midTurnWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard let self, !Task.isCancelled else { return }
                let stale = Date.now.timeIntervalSince(lastRowAt) > TranscriptBuilder.midTurnStaleAfter
                guard self.isOnScreen || stale, !self.isWorking, !self.isFinishing, !self.isFetching else { continue }
                // Its rebuild watches again while the turn is still going.
                self.reload()
                return
            }
        }
    }

    /// Hermes says nothing runs on the chat (an attach: after a relaunch, back from the background)
    /// while its stored rows stop mid-work in the person's own turn (`TranscriptBuilder.endsOwnMidTurn`):
    /// the turn died there (a gateway restart), and showed as working for 20 minutes. The app looks
    /// again on `TurnRecovery`'s backoff, quietly; nothing more stored, it ended there, "Stopped"
    /// (`docs/chat.md` §2). A turn running here meanwhile, or rows stored after it, end the looks.
    private func recoverStoredMidTurn() {
        guard midTurnRecovery == nil, heldOver == nil, midTurnEndedAt != TranscriptBuilder.lastTurnRowID(rawMessages),
              TranscriptBuilder.endsOwnMidTurn(rawMessages) else { return }
        let began = Date.now
        midTurnRecovery = Task { [weak self] in
            defer { self?.midTurnRecovery = nil }
            var recovery = TurnRecovery()
            var step = recovery.next(after: .partway)
            while case .wait(let seconds) = step {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled, self.live == nil else { return }
                let look = await self.lookAtStoredMidTurn(within: TurnRecovery.timeout(elapsed: Date.now.timeIntervalSince(began)))
                step = recovery.next(after: look, elapsed: Date.now.timeIntervalSince(began))
            }
            guard let self, !Task.isCancelled, self.live == nil, step == .settle else { return }
            self.settleStoredMidTurn()
        }
    }

    /// The Bot's roster settled its own turn at stored row `row`, with nothing running for it
    /// (`BotRoster.settleOwnTurn`): kept as this chat's own mark (`KeptTurn`), so the chat shows it
    /// ended there too, after a relaunch as well, rather than working.
    func turnSettledByRoster(at row: Int) {
        midTurnEndedAt = row
        guard loadState == .loaded, live == nil, heldOver == nil, runsElsewhere else { return }
        rebuild(from: rawMessages)
    }

    /// The chat settled its last turn: finished, or ended where Hermes stored it (its `KeptTurn`
    /// mark, which the roster reads), or lost with the reason. The Bot's row, tile, face and working
    /// lines follow at once (`BotRoster.chatSettledTurn`, `docs/bots-groups-skills.md` §1.2). One the
    /// chat lost track of isn't settled: the roster keeps asking after it (`BotRoster.chatLostTurn`).
    private func announceSettledTurn(lost: Bool = false) {
        guard let botName, let roster else { return }
        if isOtherBotChat {
            roster.otherChatsMayHaveMoved(botName)
            return
        }
        if lost {
            roster.chatLostTurn(botName, rows: rawMessages)
        } else {
            roster.chatSettledTurn(botName)
        }
    }

    /// The chat's stored turn stops mid-work and nothing runs for it: it ended there, "Stopped", and
    /// stays so across launches (`midTurnEndedAt`) until a row is stored after it.
    private func settleStoredMidTurn() {
        guard TranscriptBuilder.endsOwnMidTurn(rawMessages), let last = TranscriptBuilder.lastTurnRowID(rawMessages) else { return }
        LoadTrace.mark(stableKey ?? "?", "a stored turn that stops mid-work, with nothing running, settled as stopped")
        midTurnEndedAt = last
        rebuild(from: rawMessages)
        announceSettledTurn()
    }

    /// One look for `recoverStoredMidTurn`: the stored chat read again.
    private func lookAtStoredMidTurn(within limit: TimeInterval) async -> TurnRecovery.Look {
        guard let sessionID else { return .gone }
        do {
            let page = try await fetchLatest(sessionID, within: limit)
            guard live == nil else { return .running }
            await applyLoaded(page)
        } catch {
            return TurnRecovery.look(after: error)
        }
        if live != nil { return .running }
        return TranscriptBuilder.endsOwnMidTurn(rawMessages) ? .partway : .stored
    }

    /// Over the API server alone, nothing but the run itself says whether a chat's turn still runs:
    /// stored rows that stop mid-work showed as working for 20 minutes. A run this device started and
    /// never heard end (it was relaunched meanwhile) is kept on the device and asked once the chat is
    /// loaded (`UnheardRun`, `docs/chat.md` §2): still running, it carries on live in its place; ended
    /// partway, it's "Stopped" at once; finished or forgotten by Hermes, the stored chat says how, on
    /// `TurnRecovery`'s backoff. A status that can't be read is asked again on the same backoff, within
    /// a minute, and at the next load after that.
    private func askUnheardRun() async {
        guard !isBotChat, unheardRunCheck == nil, live == nil, !isFinishing, let runID = keptTurn.runID,
              let client = workspace?.client else { return }
        let began = Date.now
        // The first look before Up Next decides whether the chat is free; the next ones meanwhile.
        if await lookAtUnheardRun(runID, client: client, within: 10) { return }
        unheardRunCheck = Task { [weak self] in
            defer { self?.unheardRunCheck = nil }
            var recovery = TurnRecovery()
            while case .wait(let seconds) = recovery.next(after: .unreachable, elapsed: Date.now.timeIntervalSince(began)) {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled else { return }
                let limit = TurnRecovery.timeout(elapsed: Date.now.timeIntervalSince(began))
                if await self.lookAtUnheardRun(runID, client: client, within: limit) { return }
            }
            // A minute of no answer: the stored turn says so, with Reload, which asks again.
            guard let self, !Task.isCancelled, self.live == nil, self.keptTurn.runID == runID,
                  TranscriptBuilder.endsOwnMidTurn(self.rawMessages),
                  let last = TranscriptBuilder.lastTurnRowID(self.rawMessages) else { return }
            self.midTurnLost = (last, .unreachable)
            self.rebuild(from: self.rawMessages)
        }
    }

    /// One look at the run for `askUnheardRun`. Returns whether it's decided: what its status says is
    /// done, or a turn runs here now and nothing is left to decide.
    private func lookAtUnheardRun(_ runID: String, client: HermesClient, within limit: TimeInterval) async -> Bool {
        let status: Result<RunStatus, any Error>
        do {
            status = .success(try await Self.within(limit) { try await client.runStatus(runID: runID) })
        } catch {
            status = .failure(error)
        }
        guard !Task.isCancelled, live == nil, !isFinishing, keptTurn.runID == runID else { return true }
        let step = UnheardRun.next(status: status, sessionID: sessionID)
        LoadTrace.mark(stableKey ?? "?", "a run whose end went unheard: \(step)")
        if step != .askAgain, midTurnLost != nil {
            // Answered after all (a Reload): the stored turn is as its rows say again.
            midTurnLost = nil
            rebuild(from: rawMessages)
        }
        switch step {
        case .follow:
            joinUnheardRun(runID, client: client)
        case .settle:
            forgetRun(runID)
            settleStoredMidTurn()
        case .readStored:
            forgetRun(runID)
            recoverStoredMidTurn()
        case .askAgain:
            return false
        }
        return true
    }

    /// The run this device started still runs: it carries on live in the place of its stored part
    /// (`LiveTurn.joining`), Stop and Steer reach it, and its stored reply shows when it ends. Its
    /// status alone is followed, saying so in the turn's live line (`RunFollow.line`): its events
    /// would replay what the stored part holds.
    private func joinUnheardRun(_ runID: String, client: HermesClient) {
        unconfirmed = nil
        if turnError?.canRetry == false { turnError = nil }
        midTurnWatch?.cancel()
        midTurnWatch = nil
        midTurnRecovery?.cancel()
        animateRows {
            let joined = LiveTurn.joining(items, sessionID: sessionID, startedAt: nil)
            if joined.rest.count != items.count { items = joined.rest }
            live = joined.live
            redirectedParts = []
        }
        if let live { turnBaseline = (live.turn.id, newestBeforeTurn, Set(items.map(\.id))) }
        turnGate = TurnSettleGate()
        isRemoteTurn = false
        turnUsesGateway = false
        failureIsRetryable = false
        apply(.runStarted(runID: runID))
        turnTask = Task { [weak self] in
            guard let self else { return }
            backgroundActivity.begin("Hermes reply")
            defer { backgroundActivity.end() }
            var ended: AssistantTurn.State?
            var heard = false
            do {
                try await follow(runID: runID, client: client, listening: false)
                heard = true
                if live?.endedUnheard == false { ended = live?.turn.state }
            } catch {
                live?.markStopped()
            }
            await finishTurn { try await self.fetchLatest($0) }
            if let ended { keepStoppedMark(ended, rows: rawMessages) }
            // Forgotten only now: a relaunch before the turn settled still asks the run.
            if heard { forgetRun(runID) }
        }
    }

    /// The run's end is known: a relaunch no longer asks it.
    private func forgetRun(_ runID: String) {
        if keptTurn.runID == runID { keptTurn.runID = nil }
    }

    /// Events for the chat's turn arrived after all (the app attached to it): the stored copy
    /// stops showing as working; the live turn carries on below.
    private func settleStoredTurn() {
        midTurnWatch?.cancel()
        midTurnWatch = nil
        guard let index = items.lastIndex(where: { if case .assistant = $0 { true } else { false } }),
              case .assistant(var turn) = items[index], turn.isWorking else { return }
        turn.state = .complete
        turn.finishedAt = rawMessages.last?.timestamp
        items[index] = .assistant(turn)
    }

    /// The stored message the turn ending now follows (`TranscriptBuilder.newestBeforeTurn`).
    private var newestBeforeTurn: Int? {
        TranscriptBuilder.newestBeforeTurn(rawMessages, ask: pendingUser?.text, sentAt: pendingUser?.timestamp)
    }
    /// `newestBeforeTurn` as the turn started: at its end the stored rows may hold the turn itself.
    /// `rows`: what was on screen then, so rows that came in while it ran never stop its hand-over.
    @ObservationIgnored private var turnBaseline: (turnID: String, newest: Int?, rows: Set<String>)?

    /// A page that starts partway through a turn starts at its next message from the person
    /// instead (the rest of that turn comes with the earlier page).
    nonisolated private static func fromTurnStart(_ messages: [SessionMessage], hasEarlier: Bool) -> [SessionMessage] {
        guard hasEarlier, let start = messages.firstIndex(where: { $0.role == "user" && $0.displayKind != "hidden" }) else { return messages }
        return Array(messages[start...])
    }

    // MARK: Transcript cache and pages

    /// Where this chat's transcript is kept on the device: per gateway, per chat.
    private var cacheKey: String? {
        if let botStoreKey { return botStoreKey }
        guard let workspace, let stableKey else { return nil }
        return "\(workspace.bot.id.uuidString)-\(stableKey)"
    }

    private func saveCache() {
        guard let cacheKey, let sessionID, let gateway = workspace?.widgets.gatewayID ?? roster?.botID else { return }
        TranscriptCache.save(cacheKey, gateway: gateway, sessionID: sessionID, messages: rawMessages, hasEarlier: hasEarlierMessages)
    }

    /// The copy of this chat the device kept (`TranscriptCache`), read off the main thread.
    private func keptTranscript() async -> TranscriptCache.Entry? {
        guard let cacheKey else { return nil }
        return await TranscriptCache.load(cacheKey)
    }

    private func showCached() async {
        await showKept(await keptTranscript())
    }

    /// The transcript this device saw last, while the gateway's copy is on its way. Also under a
    /// message that went out before anything showed (`historyUnderTurn`).
    private func showKept(_ cached: TranscriptCache.Entry?) async {
        guard let cached else { return }
        let messages = turnInFlight ? historyUnderTurn(cached.messages) : cached.messages
        guard !messages.isEmpty else { return }
        let built = await Self.prepare(messages, hasEarlier: cached.hasEarlier, hidesSilence: botName != nil)
        await preloadImages(for: built)
        guard items.isEmpty, !isFinishing, !Task.isCancelled else { return }
        hasEarlierMessages = cached.hasEarlier
        rebuild(from: messages, built: built)
        loadState = .loaded
        LoadTrace.mark(stableKey, "showed cache (\(messages.count) rows\(turnInFlight ? ", under a turn" : ""))")
    }

    /// A message of yours is on its way or being answered.
    private var turnInFlight: Bool { pendingUser != nil || live != nil }

    /// The stored rows from before the turn in flight (`TranscriptBuilder.history`).
    private func historyUnderTurn(_ messages: [SessionMessage]) -> [SessionMessage] {
        TranscriptBuilder.history(messages, before: pendingUser?.text, sentAt: pendingUser?.timestamp ?? live?.turn.startedAt)
    }

    /// The chat's history came only after a message went out (a busy Mac answers slowly, and
    /// sending doesn't wait for it): it goes in above that message rather than being dropped, which
    /// left the chat showing nothing but the message. Only while nothing is shown; the turn's end
    /// brings its stored copy as it always does.
    private func showHistoryUnderTurn(_ transcript: SessionTranscript) async {
        guard items.isEmpty, turnInFlight, !isFinishing else { return }
        let history = historyUnderTurn(transcript.messages)
        guard !history.isEmpty,
              let merged = merge(SessionTranscript(sessionID: transcript.sessionID, messages: history, hasEarlier: transcript.hasEarlier))
        else { return }
        let built = await Self.prepare(merged, hasEarlier: hasEarlierMessages, hidesSilence: botName != nil)
        await preloadImages(for: built)
        guard !Task.isCancelled, items.isEmpty, turnInFlight, !isFinishing else { return }
        rebuild(from: merged, built: built)
        loadState = .loaded
        LoadTrace.mark(stableKey, "history under a turn (\(merged.count) rows)")
    }

    /// A page of the stored transcript, from wherever this chat is served.
    private func fetchPage(_ id: String, limit: Int, offset: Int) async throws -> SessionTranscript {
        if let botName, let roster {
            return try await roster.transcript(storedSessionID: id, profile: botName, limit: limit, offset: offset)
        }
        if let client = workspace?.client {
            return try await client.transcript(sessionID: id, limit: limit, offset: offset)
        }
        if let roster = gatewayRoster {
            return try await roster.transcript(storedSessionID: id, profile: gatewayProfile ?? "default", limit: limit, offset: offset)
        }
        throw GatewaySocket.Failure.notConnected
    }

    /// The newest page, reaching back to the rows already held so nothing between them goes
    /// missing (a long turn can add more rows than a page). With rows held (shown, or cached),
    /// a short page first: what's new lands without the dashboard reading and sending 150 rows.
    private func fetchLatest(_ id: String, holding kept: [SessionMessage]? = nil) async throws -> SessionTranscript {
        let held = rawMessages.isEmpty ? kept ?? [] : rawMessages
        let size = held.isEmpty ? SessionTranscript.firstPage : SessionTranscript.catchUpPage
        var page = try await fetchPage(id, limit: size, offset: 0)
        var rounds = 0
        while !page.reaches(rawMessages.isEmpty ? held : rawMessages), rounds < 10 {
            let more = try await fetchPage(id, limit: 200, offset: page.messages.count)
            page = SessionTranscript(
                sessionID: page.sessionID,
                messages: SessionTranscript.merge(earlier: more.messages, before: page.messages),
                hasEarlier: more.hasEarlier
            )
            rounds += 1
        }
        return page
    }

    /// `fetchLatest`, given up as a timeout after `limit` seconds (`nil`: as long as it takes). A
    /// recovery's reads end within its minute however long a frozen backend holds them (`TurnRecovery`).
    private func fetchLatest(_ id: String, within limit: TimeInterval?) async throws -> SessionTranscript {
        guard let limit else { return try await fetchLatest(id) }
        return try await Self.within(limit) { try await self.fetchLatest(id) }
    }

    /// `operation`, given up as a timeout after `limit` seconds.
    private static func within<Value: Sendable>(_ limit: TimeInterval, _ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        try await withThrowingTaskGroup(of: Value?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(limit))
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw URLError(.timedOut) }
            return value
        }
    }

    /// A short page fetched while the kept copy went up (`fetchLatest(holding:)`) goes in below
    /// it. A kept copy that didn't go up after all (something else was shown first) gets a whole
    /// first page instead.
    private func latest(_ page: SessionTranscript, overKept kept: TranscriptCache.Entry?, id: String) async throws -> SessionTranscript {
        guard rawMessages.isEmpty, kept?.messages.isEmpty == false, page.hasEarlier else { return page }
        return try await fetchLatest(id)
    }

    /// The page before the earliest message held (scrolling up).
    func loadEarlier() async {
        guard hasEarlierMessages, !isLoadingEarlier, let sessionID else { return }
        isLoadingEarlier = true
        defer { isLoadingEarlier = false }
        let held = rawMessages
        guard let page = try? await SessionTranscript.above(held, fetch: { offset in
            try await fetchPage(sessionID, limit: 200, offset: offset)
        }), self.sessionID == sessionID, !isFinishing, startsWhere(held) else { return }
        // Folded off the main thread, with the replies that go in just above what's on screen
        // parsed ahead (scrolling up shows them next).
        let base = rawMessages
        let merged = SessionTranscript.merge(earlier: page.messages, before: base)
        let built = await Self.prepare(merged, hasEarlier: page.hasEarlier, hidesSilence: botName != nil, warming: items.count)
        await preloadImages(for: built)
        guard self.sessionID == sessionID, startsWhere(held) else { return }
        // Said with the rows, in the same update: said as the page arrived, the chat showed its
        // start (no loading row) while the page was still being folded.
        hasEarlierMessages = page.hasEarlier
        if rawMessages == base {
            rebuild(from: merged, built: built)
        } else {
            // A turn ended meanwhile: fold the page in with what it brought.
            rebuild(from: SessionTranscript.merge(earlier: page.messages, before: rawMessages))
        }
        saveCache()
    }

    /// Whether the transcript still starts at the message `rows` start at, so a page read to go
    /// above them still fits. A turn that ended meanwhile can bring a page that replaced them all.
    private func startsWhere(_ rows: [SessionMessage]) -> Bool {
        guard let first = rows.first, let current = rawMessages.first else { return rows.isEmpty && rawMessages.isEmpty }
        return current.isSameMessage(as: first)
    }

    /// Everything from the start (branching counts the rows before its point).
    private func loadAllEarlier() async {
        var pages = 0
        while hasEarlierMessages, pages < 50 {
            let before = rawMessages.count
            await loadEarlier()
            pages += 1
            if rawMessages.count == before { break }
        }
    }

    /// Captions kept by text find their stored rows: the newest message with that text.
    private func matchCaptions() {
        guard !captionsByText.isEmpty else { return }
        for (text, caption) in captionsByText {
            let row = items.last { if case .user(let entry) = $0 { entry.text == text && entry.isFromPerson } else { false } }
            if let row {
                userCaptions[row.id] = caption
                captionsByText[text] = nil
            }
        }
    }

    /// The stored rows that replace the ones shown while the turn ran keep their on-screen
    /// identities (`IdentityHandOver`).
    /// - Parameters:
    ///   - existing: the rows on screen before these stored rows came.
    ///   - before: the rows on screen when the turn started. Unknown, every row in `existing`
    ///     counts as older than the turn.
    private func handOverIdentity(shown: [TranscriptItem], existing: Set<String>, before: Set<String>?) {
        let matches = IdentityHandOver.matches(shown: shown, in: items, existing: existing, before: before ?? existing)
        // Handed over once, it stays: a later turn never takes a row's identity away.
        for (stored, live) in matches where rowAliases[stored] == nil { rowAliases[stored] = live }
    }

    /// Puts command cards and notes back after the items they followed, and answered questions
    /// into their turn's reply (`QuestionPlacement`).
    private func mergeLocalItems(into built: [TranscriptItem]) -> [TranscriptItem] {
        guard !localItems.isEmpty else { return built }
        var merged = built
        let ids = Set(built.map(\.id))
        var questions: [(after: String?, notice: Notice)] = []
        for (anchor, _, _, visible, item) in localItems where !ids.contains(item.id) {
            if case .notice(let notice) = item, notice.question != nil {
                if visible { questions.append((anchor, notice)) }
                continue
            }
            if let index = anchor.flatMap({ id in merged.firstIndex { $0.id == id } }) {
                var insertAt = index + 1
                // Keep several local items after the same anchor in the order they were made.
                while insertAt < merged.count, localItems.contains(where: { $0.item.id == merged[insertAt].id }) { insertAt += 1 }
                merged.insert(item, at: insertAt)
            } else {
                merged.append(item)
            }
        }
        return QuestionPlacement.place(questions, in: merged)
    }

    private func appendLocal(_ item: TranscriptItem) {
        if case .notice(let notice) = item, notice.question != nil {
            let anchor = QuestionPlacement.anchor(in: items)
            localItems.append((anchor, nil, nil, true, item))
            items = QuestionPlacement.place([(anchor, notice)], in: items)
        } else {
            localItems.append((items.last?.id, nil, nil, true, item))
            items.append(item)
        }
    }

    private func updateCommand(_ id: String, _ change: (inout CommandEntry) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }), case .command(var entry) = items[index] {
            change(&entry)
            items[index] = .command(entry)
            if let local = localItems.firstIndex(where: { $0.item.id == id }) {
                localItems[local].item = .command(entry)
            }
        }
    }

    /// Try Again on a command that didn't run (`docs/errors.md` §8.6): its card goes and the
    /// command runs again.
    func retryCommand(_ entry: CommandEntry) {
        guard !holdsForFreshStart else { return }
        removeLocal(entry.id)
        runCommand(entry.name, argument: entry.argument)
    }

    private func removeLocal(_ id: String) {
        items.removeAll { $0.id == id }
        localItems.removeAll { $0.item.id == id }
    }

    // MARK: Sent parts

    /// A skill's model-facing message replaces what the person typed in the stored history; this
    /// remembers what they typed (and the skills) so a reload shows it the same way.
    private struct SentParts: Codable {
        var text: String
        var skills: [String]
        var references: [MessageReference]?
        var command: MessageParts.Command?
    }

    private static func partsKey(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(160))
    }

    /// Keeps what the message was made of (skills, Bots and files inline) under both what the
    /// gateway stores and what was typed, so a reload draws it the same way.
    private func rememberParts(prompt: String, text: String, skills: [String]) {
        guard let key = stableKey else { return }
        let defaultsKey = "parts.\(key)"
        var stored = (UserDefaults.standard.data(forKey: defaultsKey)).flatMap { try? JSONDecoder().decode([String: SentParts].self, from: $0) } ?? [:]
        let references = turnParts.map { MessageParts.valid($0.references, in: text) } ?? []
        let parts = SentParts(text: text, skills: skills, references: references)
        stored[Self.partsKey(prompt)] = parts
        if !text.isEmpty { stored[Self.partsKey(text)] = parts }
        if stored.count > 60 { stored = Dictionary(uniqueKeysWithValues: stored.suffix(60).map { ($0.key, $0.value) }) }
        UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: defaultsKey)
    }

    private func restoreParts(in items: inout [TranscriptItem]) {
        guard let key = stableKey,
              let data = UserDefaults.standard.data(forKey: "parts.\(key)"),
              let stored = try? JSONDecoder().decode([String: SentParts].self, from: data), !stored.isEmpty else { return }
        for index in items.indices {
            guard case .user(var entry) = items[index], let parts = stored[Self.partsKey(entry.text)] else { continue }
            entry.text = parts.text
            entry.skillNames = parts.skills
            entry.parts = MessageParts(body: parts.text, references: parts.references ?? [], skills: parts.skills, command: parts.command)
            items[index] = .user(entry)
        }
    }

    /// The images `resolveImages` would read for these rows, read off the main thread first, so
    /// building the rows finds them in memory. (Rows aren't redrawn for images that arrive later.)
    private func preloadImages(for items: [TranscriptItem]) async {
        guard let store = workspace?.imageStore, let key = stableKey else { return }
        var wanted: [(entryID: String, slots: [SentImageStore.Slot])] = []
        var occurrences: [String: Int] = [:]
        for item in items {
            guard case .user(let entry) = item, entry.imagePlaceholderCount > 0 else { continue }
            let occurrence = occurrences[entry.text, default: 0]
            occurrences[entry.text] = occurrence + 1
            guard userImages[entry.id] == nil else { continue }
            let slots = store.slots(conversation: key, text: entry.text, occurrence: occurrence)
            if !slots.isEmpty { wanted.append((entry.id, slots)) }
        }
        let files = wanted.flatMap(\.slots).compactMap { slot -> URL? in
            if case .file(_, let url) = slot { url } else { nil }
        }
        guard !files.isEmpty else { return }
        let contents = await SentImageStore.read(files)
        for (entryID, slots) in wanted where userImages[entryID] == nil {
            let images = slots.compactMap { slot -> ImageAttachment? in
                switch slot {
                case .ready(let image): image
                case .file(let id, let url): contents[url].flatMap { ImageAttachment(jpegData: $0, id: id) }
                }
            }
            if !images.isEmpty { userImages[entryID] = images }
        }
    }

    /// Re-attaches locally kept images to user messages the server stored with photo lines
    /// (`@image:` paths and `[screenshot]` placeholders, ``StoredImages``).
    private func resolveImages(in items: [TranscriptItem]) {
        guard let store = workspace?.imageStore, let key = stableKey else { return }
        var occurrences: [String: Int] = [:]
        for item in items {
            guard case .user(let entry) = item, entry.imagePlaceholderCount > 0 else { continue }
            let occurrence = occurrences[entry.text, default: 0]
            occurrences[entry.text] = occurrence + 1
            if userImages[entry.id] == nil {
                let images = store.images(conversation: key, text: entry.text, occurrence: occurrence)
                if !images.isEmpty { userImages[entry.id] = images }
            }
        }
    }

    // MARK: - Sending

    /// Reply (swipe, menu, or chosen words): the passage joins the bar in the composer and
    /// flashes for a moment where it is (`chatReplyQuote`). With three already there, nothing is
    /// added and the bar says why (`replyQuotesLimit`).
    func reply(to rowID: String, author: String, passage: String) {
        switch replyingTo.add(author: author, quote: passage, rowID: rowID) {
        case .added, .alreadyQuoted: flash(rowID, why: .quoted)
        case .full: AccessibilityNotification.Announcement(QuotedReply.Draft.limitNote).post()
        case .empty: break
        }
    }

    /// A quote's ✕ in the bar.
    func removeQuote(_ id: QuotedReply.Passage.ID) {
        replyingTo.remove(id)
    }

    /// Puts the bar's quotes in front of the message's own words, each its own block quote, and
    /// empties the bar. Every way a message goes uses it (Send, Steer, Redirect, Send Next, Ask
    /// Aside, Run in Background, a queued message edited), so no Send leaves its quotes behind
    /// (`docs/follow-ups.md` §1). This device remembers where each came from, so the bubble can
    /// say whose it was and jump back to it. A message with no words of its own keeps them in
    /// the bar.
    private func applyQuotes(to parts: inout MessageParts) {
        guard let composed = replyingTo.compose(parts.body) else { return }
        parts.references = parts.references.map { var moved = $0; moved.location += composed.shift; return moved }
        parts.body = composed.text
        if let chat = inboxKey {
            for passage in replyingTo.passages {
                QuoteMemory.remember(passage.quote, author: passage.author, rowID: passage.rowID, chat: chat)
            }
        }
        replyingTo.removeAll()
    }

    /// A message that didn't go (an aside or a background task refused) comes back as it was:
    /// its quotes in the bar, its words in the field. Quotes already in the bar stay; the
    /// returning ones join them.
    private func restoreUnsent(_ text: String) {
        guard draft.isEmpty else { return }
        let opened = openQuoted(text)
        draft = opened.message
        for passage in opened.draft.passages {
            replyingTo.add(author: passage.author, quote: passage.quote, rowID: passage.rowID)
        }
    }

    /// A message's quotes, each with the author and row this device remembers for it, and its
    /// own words: to edit it again, or to show its quotes in the queue.
    func openQuoted(_ text: String) -> (draft: QuotedReply.Draft, message: String) {
        let chat = inboxKey
        let fallback = botName.flatMap { botTitle($0) } ?? "Hermes"
        return QuotedReply.Draft.opening(text, fallbackAuthor: fallback) { quote in
            QuoteMemory.source(of: quote, chat: chat).map { (author: $0.author, rowID: $0.rowID) }
        }
    }

    /// Flashes a row (a quote's source, or the passage just quoted).
    func flash(_ rowID: String, why: QuotedReply.Flash = .shown, animated: Bool = true, window: UUID? = nil) {
        flashRequest = FlashRequest(rowID: rowID, count: (flashRequest?.count ?? 0) + 1, why: why,
                                    animated: animated, window: window)
    }

    /// Stages content handed off from the Share Extension or the "Send to Bot" shortcut in the
    /// composer (`docs/composer.md` §8.4). It never sends: shared content is untrusted, so the
    /// person reads it here and taps Send.
    func receiveShared(text: String, images: [ImageAttachment], files newFiles: [FileAttachment]) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !images.isEmpty || !newFiles.isEmpty else { return }

        if !trimmed.isEmpty {
            let existing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            draft = existing.isEmpty ? trimmed : "\(existing)\n\n\(trimmed)"
        }
        if !images.isEmpty {
            let room = max(0, ShareMessageComposer.maxImages - attachments.count)
            attachments.append(contentsOf: images.prefix(room))
        }
        if !newFiles.isEmpty {
            files.append(contentsOf: newFiles)
        }
    }

    func send() {
        // Before anything leaves the field: what's typed, an answer and an edited message too, stays
        // there and moves to the new chat.
        guard !holdsForFreshStart else { return }
        if let target = helperSteerTarget, hasDraftText {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            draft = ""
            helperSteerTarget = nil
            if let helper = helpers.helper(target.helperID) { helpers.steer(helper, text: text) }
            return
        }
        // The helper stopped taking notes before this Send: the note stays in the field rather
        // than going to Hermes as a steer it wasn't written as, and the composer writes to Hermes
        // from now on.
        if let lapsed = pickedHelperTarget, helperSteerTarget == nil {
            pickedHelperTarget = nil
            if hasDraftText {
                addReceipt(String(localized: "Not sent · helper \(lapsed.number) finished. Send again to send it to Hermes."), symbol: "info.circle")
                return
            }
        }
        // A picture, a file, a quote or a command that goes without answering: once it has gone,
        // the dock keeps saying why the question still waits (`needsYouDockWords`).
        let passing = passingRequest
        if let command = draftCommand {
            let argument = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard canSendCommand else { return }
            draftCommand = nil
            runCommand(command, argument: argument.isEmpty ? nil : argument)
            sentPast(passing)
            return
        }
        if sendComposerAnswer() { return }
        if let editing, !isWorking {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            self.editing = nil
            draft = ""
            branch(at: .before(editing.id), thenSend: text)
            return
        }
        if editingQueued != nil || canSendFollowUp {
            sendFollowUp()
            sentPast(passing)
            return
        }
        if canSendQueued, let first = queue.first {
            sendQueued(first)
            return
        }
        let queues = canQueue
        guard canSend || queues else { return }
        var parts = draftParts
        // A typed "/skill …" is the same as one chosen from the menu.
        if let catalog = slashCatalog, catalog.isLoaded, usesGateway {
            let leading = SlashCommands.leadingSkills(in: parts.body, skills: catalog.skillNames)
            if !leading.skills.isEmpty {
                let removed = parts.body.utf16.count - leading.body.utf16.count
                parts.skills = Array((parts.skills + leading.skills).prefix(MessageParts.maxSkills))
                parts.references = MessageParts.valid(parts.references.map { var moved = $0; moved.location -= removed; return moved }, in: leading.body)
                parts.body = leading.body
            }
        }
        // A command runs; it isn't sent to the model as text.
        if parts.skills.isEmpty, parts.references.isEmpty, attachments.isEmpty, files.isEmpty, let command = SlashCommands.parse(parts.body) {
            runCommand(command.name, argument: command.argument)
            sentPast(passing)
            return
        }
        addTypedReferences(to: &parts)
        applyQuotes(to: &parts)
        let images = attachments
        let documents = files
        draft = ""
        draftReferences = []
        attachments = []
        files = []
        skills = []
        if waitsForChat || queues {
            // Another Hermes process holds the chat, or a turn this one can't steer: this waits
            // behind what already does, and goes when the chat is free.
            if isStopping { sendsAfterStop = true }
            animateRows {
                queue.append(QueuedFollowUp(text: parts.body, parts: parts.hasStructure ? parts : nil, skills: parts.skills,
                                            images: images, files: documents))
            }
            sentPast(passing)
            return
        }
        start(text: parts.body, images: images, files: documents, skills: parts.skills, parts: parts)
        sentPast(passing)
        ChatSounds.play(.sent)
    }

    /// The request on show that Send is about to pass without answering it: the draft carries a
    /// picture, a file, a quote or a command.
    private var passingRequest: String? {
        switch composerRoute {
        case .message(.quote), .message(.attachment), .command:
            if case .request(let request)? = WaitingItem.shown(waitingItems, selected: shownWaitingID)?.item { return request.id }
            return nil
        case .none, .answer, .answerStep, .message: return nil
        }
    }

    /// Records that the draft went past `request` (`passingRequest`), once it has gone.
    private func sentPast(_ request: String?) {
        if let request { sentWithoutAnswering = request }
    }

    /// Hermes refused the message because another of its processes holds the chat (a Bot answering
    /// another Bot's message in its one-shot `hermes chat`, a routine): it takes one writer per
    /// chat (4090 `SESSION_NOT_OWNED`, or the turn refused once taken). The message waits at the
    /// top of Up Next, nothing lost, which says what holds the chat, and goes once the chat is
    /// free: when its stored turn is seen to end, else after 30 s, 1 and 2 minutes, then every 5.
    /// - Parameter holder: what holds it, when Hermes's refusal says (the gateway's own turn, its chat
    ///   limit) rather than the chat's stored rows (`SendRefusal.holder`).
    private func waitForChat(_ item: QueuedFollowUp, hold: ChatHold?, holder: ChatHolder? = nil) {
        endDelivery()
        pendingUser = nil
        live = nil
        isStopping = false
        // It was going: first in line, with its skills and mentions.
        animateRows { queue.insert(item, at: 0) }
        waitsForChat = true
        if let hold {
            chatHold = hold
            describeHold()
        } else if let holder {
            chatHold = nil
            chatHolder = holder
        }
        chatWaitAttempts += 1
        let delays: [Double] = [30, 60, 120]
        retryChat(after: chatWaitAttempts <= delays.count ? delays[chatWaitAttempts - 1] : 300)
        // The stored rows say what holds it, and watch for it to let go (`watchMidTurn`).
        if !isFetching { reload() }
    }

    /// Hermes refused the message with a reason (4090, `SendRefusal`): it waits for the chat, waits
    /// held for the person, or comes back to them with Hermes's words.
    private func refused(_ refusal: SendRefusal, text: String, images: [ImageAttachment], files: [FileAttachment]) {
        ConnectionLog.logger.notice("chat: Hermes refused a message (\(String(describing: refusal.reason), privacy: .public))")
        switch refusal.action {
        case .waitsForChat:
            dropDeferredRedirects(voiceTurnControl.clearLiveTurn())
            var hold: ChatHold?
            if case .chatHeld(let held) = refusal.reason { hold = held }
            waitForChat(sentItem(text: text, images: images, files: files, note: .refused(refusal)), hold: hold, holder: refusal.holder)
        case .settleOnGateway:
            // Only the gateway settles what blocks it: the message waits, held, and never goes by
            // itself (retrying every few minutes only repeated the refusal).
            dropDeferredRedirects(voiceTurnControl.clearLiveTurn())
            endDelivery()
            pendingUser = nil
            live = nil
            isStopping = false
            var item = sentItem(text: text, images: images, files: files, note: .refused(refusal))
            item.isHeld = true
            animateRows { queue.insert(item, at: 0) }
            // Sending it again only repeats the refusal: the banner says what settles it, and the
            // row's Send stays the person's choice.
            refusedNotice = RefusedNotice(problem: .refusal(refusal), heldItemID: item.id)
        case .checkTheChat, .tryAgain:
            // `.checkTheChat` only before the prompt left (it can't): handled with the turn above.
            restoreDraft(text: text, images: images, files: files, error: Problem.refusal(refusal))
        }
    }

    /// The message this turn sent, whole: its skills and mentions with its words and attachments.
    private func sentItem(text: String, images: [ImageAttachment], files: [FileAttachment], note: UpNextNote? = nil) -> QueuedFollowUp {
        QueuedFollowUp(text: text, parts: turnParts?.hasStructure == true ? turnParts : nil, skills: turnSkills,
                       images: images, files: files, note: note)
    }

    /// What holds the chat, from the refusal and what its stored rows show running. Once Hermes's
    /// own work was seen holding it, a turn ending doesn't make it a terminal: the message goes.
    private func describeHold() {
        guard let chatHold else { return }
        let turn = ElsewhereTurn.of(rawMessages)
        if turn == nil, chatHolder?.isHermesWork == true { return }
        let holder = chatHold.holder(of: turn, inBotChat: isBotChat)
        if holder != chatHolder { chatHolder = holder }
    }

    /// Hermes refused a turn it had already taken: another of its processes holds the chat
    /// (`ChatHold`, a bare `error` event). Never a failure card: a message sent from here waits in
    /// Up Next like one refused at once (Hermes keeps the copy it stored at the send, so that one
    /// shows twice), and a turn Hermes started itself, a finished process's notice, just doesn't
    /// run; the chat shows what holds it from its stored rows.
    private func turnHeld(_ hold: ChatHold) {
        guard let current = live, !current.isFinished else { return }
        guard current.turn.steps.isEmpty, current.turn.answer.isEmpty, current.pendingText.isEmpty else {
            // Under way already: not a refusal Hermes sends, but if it does, its words end the turn.
            applyToLive(SequencedTurnEvent(seq: nil, event: .held(hold)))
            return
        }
        ConnectionLog.logger.notice("chat: Hermes refused a turn it had taken, the chat is held by \(hold.surface ?? "?", privacy: .public) (\(self.isRemoteTurn ? "its own turn" : "a send from here", privacy: .public))")
        settleFallback?.cancel()
        settleFallback = nil
        turnBaseline = nil
        let fromHere = !isRemoteTurn
        isRemoteTurn = false
        isBotTurnOpen = false
        if fromHere {
            waitForChat(sentItem(text: lastUserText, images: lastUserImages, files: lastUserFiles), hold: hold)
        } else {
            endDelivery()
            animateRows {
                pendingUser = nil
                redirectedParts = []
                live = nil
            }
            if !isFetching { reload() }
        }
        if let botTurnDone {
            self.botTurnDone = nil
            botTurnDone.resume()
        }
    }

    private func retryChat(after seconds: Double) {
        chatWaitRetry?.cancel()
        chatWaitRetry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.waitsForChat else { return }
            self.waitsForChat = false
            self.drainQueueIfIdle()
        }
    }

    /// `@handle`s and `@file:` paths typed by hand look the same once sent as picked ones.
    private func addTypedReferences(to parts: inout MessageParts) {
        let typed = referenceVocabulary.references(in: parts.body).filter { found in
            !parts.references.contains { NSIntersectionRange($0.range, found.range).length > 0 }
        }
        if !typed.isEmpty { parts.references = MessageParts.valid(parts.references + typed, in: parts.body) }
    }

    /// The names typed text can refer to in this chat.
    var referenceVocabulary: ReferenceVocabulary {
        var handles = Set<String>()
        if let roster = workspace?.roster {
            for bot in roster.visibleBots + roster.hiddenBots {
                for form in [bot.mentionTag, bot.handle, bot.name] where !form.isEmpty { handles.insert(form.lowercased()) }
            }
        }
        let catalog = slashCatalog
        return ReferenceVocabulary(
            handles: handles,
            commands: ReferenceVocabulary.knownCommands.union(catalog?.commands.map { $0.name.lowercased() } ?? []),
            skills: catalog?.skillNames ?? []
        )
    }

    // MARK: Commands (docs/commands-and-references.md)

    /// The "/" menu's entries for this chat's profile.
    var slashCatalog: SlashCatalog? {
        workspace?.slashCatalog(profile: gatewayProfile)
    }

    /// Loads skills and commands over the gateway protocol, when it's there.
    func loadSlashCatalog() {
        guard usesGateway, let roster = gatewayRoster, let catalog = slashCatalog else { return }
        catalog.load(roster: roster, profile: gatewayProfile)
    }

    /// /update's or /restart's card: the job on the dashboard, or why it couldn't start.
    private func startGatewayJob(_ name: String) {
        let setup = workspace?.setup
        let ref = name == "update" ? setup?.updateHermes() : setup?.restartGateway()
        let entry = CommandEntry(name: name, argument: nil, outcome: ref == nil
            ? .failed(.noBotModeCommand(name: name, headline: name == "update" ? SetupCenter.needsBotModeToUpdate : SetupCenter.needsBotModeToRestart))
            : .running(nil))
        if let ref { commandJobs[entry.id] = ref }
        appendLocal(.command(entry))
    }

    /// Runs a slash command. The app handles its own (new chat, rename, model, reasoning, retry,
    /// stop, steer, queue…); the rest run on the gateway (`slash.exec`, then
    /// `command.dispatch`), and the chat shows a command card with what came of it.
    func runCommand(_ rawName: String, argument rawArgument: String?) {
        guard !holdsForFreshStart else { return }
        let name = SlashCommands.canonical(rawName)
        let argument = rawArgument?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasArgument = !(argument ?? "").isEmpty
        draftCommand = nil
        draft = ""
        switch name {
        case "new":
            if isBotChat {
                // Bot Chats don't reset: they compact, and the note says why (`compactBotChat`).
                start(text: "/new", images: [], files: [])
            } else {
                workspace?.startNewChat(title: hasArgument ? argument : nil)
            }
            return
        case "compress" where isBotChat:
            start(text: "/compact", images: [], files: [])
            return
        case "retry":
            retryLastMessage()
            return
        case "stop":
            stop()
            return
        case "branch" where !isBotChat:
            branch()
            return
        case "steer" where hasArgument:
            if isWorking { steer(argument!) } else { start(text: argument!, images: [], files: []) }
            return
        case "queue" where hasArgument:
            if isWorking || isFinishing || isBotTurnOpen { queue.append(QueuedFollowUp(text: argument!)) } else { start(text: argument!, images: [], files: []) }
            return
        case "btw" where hasArgument && isWorking && usesGateway:
            askAside(argument!)
            return
        case "bg" where hasArgument && usesGateway:
            runInBackground(argument!)
            return
        case "model":
            guard hasArgument else { draft = "/model "; return }
            if let selection = modelSelection(for: argument!) {
                pickModel(selection)
                appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .note(String(localized: "Model changed to \(ModelNames.display(selection.model))")))))
            } else {
                // docs/errors.md §8.6 model.unknown
                appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .failed(.modelUnknown(name: argument!)))))
            }
            return
        case "reasoning":
            guard hasArgument else { draft = "/reasoning "; return }
            let wanted = argument!.lowercased()
            if let level = ReasoningEffort(rawValue: wanted) ?? ReasoningEffort.allCases.first(where: { ReasoningNames.title(for: $0).lowercased() == wanted }) ?? (wanted == "off" ? .off : nil) {
                reasoningEffort = level
                appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .note(String(localized: "Reasoning set to \(ReasoningNames.title(for: level))")))))
            } else if wanted == "auto" {
                reasoningEffort = nil
                appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .note(String(localized: "Reasoning set to Auto")))))
            } else {
                // docs/errors.md §8.6 model.reasoningSilent: a value that isn't a level says so.
                let levels = ["auto", "off"] + ReasoningEffort.allCases.filter { $0 != .off }.map(\.rawValue)
                appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .failed(.reasoningInvalid(value: argument!, levels: levels)))))
            }
            return
        case "title" where !isBotChat:
            guard hasArgument else { draft = "/title "; return }
            let entry = CommandEntry(name: name, argument: argument, outcome: .running(nil))
            appendLocal(.command(entry))
            Task {
                // docs/errors.md §8.6 list.titleBlamed: the empty-chat line only for a chat Hermes
                // hasn't saved yet; any other failure gives its cause.
                guard let workspace, let key = stableKey, let session = workspace.session(forKey: key) else {
                    updateCommand(entry.id) { $0.outcome = .failed(.titleFailed(cause: nil)) }
                    return
                }
                do {
                    try await workspace.rename(session, to: argument!)
                    updateCommand(entry.id) { $0.outcome = .note(String(localized: "Renamed to “\(argument!)”")) }
                } catch {
                    let cause = problem(error, .backend)
                    updateCommand(entry.id) { $0.outcome = .failed(.titleFailed(cause: cause)) }
                }
            }
            return
        case "update", "restart":
            // Hermes runs /update only from messaging platforms and both are terminal commands
            // on its desktop surface, so the app starts them on the dashboard, as Settings →
            // Setup does, and the card streams their lines (`docs/setup.md` §4.2a).
            let setup = workspace?.setup
            if name == "restart", let setup {
                // Replies running on the gateway get only its drain time: ask first while any
                // run (`alertRestartRunning`).
                Task { [weak self] in
                    let pending = await setup.confirmingRestart { [weak self] in self?.startGatewayJob(name) }
                    self?.pendingRestart = pending
                }
                return
            }
            startGatewayJob(name)
            return
        case "goal":
            if hasArgument, !["clear", "stop", "off", "done"].contains(argument!.lowercased()) {
                goal = argument
            } else if hasArgument {
                goal = nil
            }
        default:
            break
        }
        guard usesGateway, let roster = gatewayRoster else {
            // docs/errors.md §8.6 cmd.noBotMode
            appendLocal(.command(CommandEntry(name: name, argument: argument, outcome: .failed(.noBotModeCommand(name: name)))))
            return
        }
        let entry = CommandEntry(name: name, argument: hasArgument ? argument : nil, outcome: .running(nil))
        appendLocal(.command(entry))
        Task { await executeOnGateway(entry, roster: roster) }
    }

    private func executeOnGateway(_ entry: CommandEntry, roster: BotRoster) async {
        let commandLine = entry.argument.map { "\(entry.name) \($0)" } ?? entry.name
        do {
            let runtime = try await ensureRuntime()
            do {
                let result = try await roster.request("slash.exec", ["session_id": .string(runtime), "command": .string(commandLine)], timeout: .seconds(120))
                // Hermes reroutes some commands (goal, plan, queue, steer, retry, undo, compress,
                // skills, bundles) to command.dispatch itself and answers with its directive.
                if result["type"]?.stringValue != nil {
                    apply(directive: result, to: entry, commandLine: commandLine)
                } else {
                    finishCommand(entry, output: result["output"]?.stringValue, warning: result["warning"]?.stringValue)
                }
                return
            } catch is GatewayRPCError {
                // Older gateways refuse those with an error instead: ask command.dispatch.
            }
            var params: [String: JSONValue] = ["name": .string(entry.name), "arg": .string(entry.argument ?? ""), "session_id": .string(runtime)]
            if let gatewayProfile { params["profile"] = .string(gatewayProfile) }
            let directive = try await roster.request("command.dispatch", params, timeout: .seconds(120))
            apply(directive: directive, to: entry, commandLine: commandLine)
        } catch {
            // docs/errors.md §8.6 cmd.failed: Hermes's own words, or the cause in short, never empty.
            let failure = Problem.command(name: entry.name, error: error, in: problemContext(.backend))
            updateCommand(entry.id) { $0.outcome = .failed(failure) }
        }
    }

    /// What a dispatched command asks for: run another command (alias), send a message (send,
    /// skill), fill the composer (prefill), or show its output (exec, plugin).
    private func apply(directive: JSONValue, to entry: CommandEntry, commandLine: String) {
        switch directive["type"]?.stringValue {
        case "alias":
            removeLocal(entry.id)
            if let target = directive["target"]?.stringValue, let parsed = SlashCommands.parse(target.hasPrefix("/") ? target : "/" + target) {
                runCommand(parsed.name, argument: parsed.argument ?? entry.argument)
            }
        case "send", "skill":
            removeLocal(entry.id)
            let typed = "/" + commandLine
            let message = directive["message"]?.stringValue ?? typed
            if directive["type"]?.stringValue == "skill" {
                // Up to five stacked skills: "/one /two the request".
                let known = slashCatalog?.isLoaded == true ? slashCatalog!.skillNames : Set(Self.leadingTokens(entry.argument ?? "").filter { SlashCommands.known($0) == nil })
                let stacked = SlashCommands.leadingSkills(in: entry.argument ?? "", skills: known)
                start(text: stacked.body, images: [], files: [], skills: Array(([entry.name] + stacked.skills).prefix(5)), prompt: message)
            } else {
                start(text: typed, images: [], files: [], prompt: message)
            }
        case "prefill":
            removeLocal(entry.id)
            draft = directive["message"]?.stringValue ?? ""
        default:
            finishCommand(entry, output: directive["output"]?.stringValue ?? directive["notice"]?.stringValue, warning: nil)
        }
    }

    /// The leading "/word" tokens of a text, without their slashes.
    private static func leadingTokens(_ text: String) -> [String] {
        var tokens: [String] = []
        for word in text.split(separator: " ") {
            guard word.hasPrefix("/"), word.count > 1 else { break }
            tokens.append(String(word.dropFirst()))
        }
        return tokens
    }

    private func finishCommand(_ entry: CommandEntry, output: String?, warning: String?) {
        let text = [output, warning].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n")
        updateCommand(entry.id) { $0.outcome = text.isEmpty ? .note(String(localized: "Done")) : CommandEntry.outcome(fromOutput: text) }
    }

    /// "claude-opus-4.6", "anthropic/claude-opus-4.6 --provider openrouter" or a display name.
    private func modelSelection(for argument: String) -> ModelSelection? {
        let parts = argument.components(separatedBy: " --provider ")
        let wanted = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
        let provider = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : nil
        for option in workspace?.modelOptions?.usableProviders ?? [] where provider == nil || option.matches(provider: provider) {
            if let model = option.models.first(where: { $0.lowercased() == wanted || ModelSelection(provider: option.slug, model: $0).shortName.lowercased() == wanted || ModelNames.display($0).lowercased() == wanted }) {
                return ModelSelection(provider: option.slug, model: model)
            }
        }
        return nil
    }

    /// A read the chat makes on its own, which a failure leaves as it was: nil then, logged as its
    /// method, domain and code, never shown (`docs/errors.md` §15.2, §8.6 cmd.completeSilent).
    private func quietRead(_ roster: BotRoster, _ method: String, _ params: [String: JSONValue] = [:],
                           timeout: Duration = .seconds(60)) async -> JSONValue? {
        await quietly(method) { try await roster.request(method, params, timeout: timeout) }
    }

    /// `quietRead` for a read built another way (a session call that names its profile).
    private func quietly(_ method: String, _ read: () async throws -> JSONValue) async -> JSONValue? {
        do {
            return try await read()
        } catch {
            let failure = error as NSError
            Self.log.notice("\(method, privacy: .public) failed: \(failure.domain, privacy: .public) \(failure.code, privacy: .public)")
            return nil
        }
    }

    /// Files and folders on the gateway for an `@path` being typed (`complete.path`).
    func completePath(_ word: String) async -> [PathCompletion] {
        guard usesGateway, let roster = gatewayRoster else { return [] }
        var params: [String: JSONValue] = ["word": .string(word)]
        if let runtimeSessionID { params["session_id"] = .string(runtimeSessionID) }
        if let gatewayProfile { params["profile"] = .string(gatewayProfile) }
        guard let result = await quietRead(roster, "complete.path", params, timeout: .seconds(10)),
              case .array(let items)? = result["items"] else { return [] }
        return items.prefix(12).compactMap { item in
            guard let text = item["text"]?.stringValue else { return nil }
            return PathCompletion(text: text, display: item["display"]?.stringValue ?? text, meta: item["meta"]?.stringValue)
        }
    }

    /// The chat's processes as the gateway lists them (`process.list`): names, folders, and the
    /// only word on exits (most processes send no event when they end).
    func refreshProcesses() async {
        // One at a time, applied in order: a look asked for meanwhile runs once this one is in.
        guard !processRefreshing else {
            processRefreshAgain = true
            return
        }
        processRefreshing = true
        defer { processRefreshing = false }
        let generation = processGeneration
        repeat {
            processRefreshAgain = false
            await listProcesses()
        } while processRefreshAgain && generation == processGeneration
        // Not after `cancelAll`: the chat is going.
        if generation == processGeneration { watchProcesses() }
    }

    private func listProcesses() async {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID,
              let result = await quietRead(roster, "process.list", ["session_id": .string(runtime)]),
              case .array(let rows)? = result["processes"] else { return }
        flushOutput()
        needsProcessList = false
        var tracker = processTracker
        // Names again once the Bots' names are in ("Message to Ada").
        tracker.rename(botName: { self.botTitle($0) })
        let endings = tracker.apply(list: rows, ignoring: clearedProcesses, botName: { self.botTitle($0) })
        processTracker = tracker
        workspace?.noteDeliveries(tracker.processes)
        for ending in endings where ending.state == .finished { showJustFinished(ending.id) }
        if endings.contains(where: { $0.state == .failed }) { failureFeedback() }
        publishProcesses(force: true)
    }

    /// Stops one process (`process.kill`). Never `process.stop`: that stops every process on the
    /// gateway. "Stopping…" until the list says it exited.
    func stopProcess(_ id: String) {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID, processTracker[id]?.isRunning == true else { return }
        processTracker.stopRequested(id)
        publishProcesses(force: true)
        Task {
            // A Stop that didn't go says why on the process (`docs/errors.md` §8.5 process.stopSilent).
            var cause: Problem?
            do {
                let result = try await roster.request("process.kill", ["session_id": .string(runtime), "process_id": .string(id)])
                if result["status"]?.stringValue == "error" {
                    let words = result["error"]?.stringValue ?? result["message"]?.stringValue ?? ""
                    cause = problem(HermesError.refused(words.isEmpty ? String(localized: "Hermes didn't stop it.") : words), .backend)
                }
            } catch {
                cause = problem(error, .backend)
            }
            if let cause {
                processTracker.stopFailed(id, cause: Problem.processStopFailed(cause: cause).cause)
                publishProcesses(force: true)
            }
            await refreshProcesses()
        }
    }

    /// The chat came on screen or left it: process exits are looked for every 5 s while it shows,
    /// every 30 s while the app is in use elsewhere (`docs/background-processes.md` §1), and a turn
    /// going on elsewhere is fetched again every 10 s while it shows.
    func screenChanged(shown: Bool) {
        isOnScreen = shown
        if shown, !openedSinceLaunch {
            openedSinceLaunch = true
            // Loaded in the background after a relaunch: what waits in Up Next goes now it's opened.
            if loadState == .loaded, !isFetching { drainQueueIfIdle(afterLoad: true) }
        }
        guard shown, processTracker.processes.contains(where: \.isRunning) else { return }
        // Back at the 5 s pace, starting with a look now.
        processWatch?.cancel()
        processWatch = nil
        watchProcesses(lookingNow: true)
    }

    /// Nothing would be lost if the workspace or roster let this chat go to keep its memory bounded
    /// (`docs/chat.md` §3c): it isn't on screen, in an Inspector window or in a Talk call, no turn
    /// runs or waits on an answer, no approval or request is open, nothing is queued or half-written
    /// (including quotes, command pills, references, dictation or an active edit), and no process
    /// or unsaved Inspector file edit is held. It loads again from Hermes when it's opened.
    var cacheEligibility: ConversationCacheEviction.Eligibility {
        ConversationCacheEviction.Eligibility(
            isOnScreen: isOnScreen,
            isInTalkCall: TalkCenter.shared.session?.conversation === self,
            isWorking: isWorking,
            isFinishing: isFinishing,
            hasLiveTurn: liveStorage != nil,
            hasPendingUser: pendingUser != nil,
            hasPendingApproval: pendingApproval != nil,
            hasWaitingApprovals: !waitingApprovals.isEmpty,
            hasOpenRequests: !requests.isEmpty,
            hasQueuedMessages: !queue.isEmpty,
            hasGatewayHeld: !gatewayHeld.isEmpty,
            hasWaitingOnGateway: waitingOnGateway > 0,
            hasDraftText: hasDraftText,
            hasDraftCommand: draftCommand != nil,
            hasDraftQuotes: !replyingTo.isEmpty,
            hasDraftReferences: !draftReferences.isEmpty,
            isDictating: isDictating,
            isEditingMessage: editing != nil || editingQueued != nil || stashedDraft != nil,
            hasAttachments: !attachments.isEmpty,
            hasFiles: !files.isEmpty,
            hasSkills: !skills.isEmpty,
            hasRunningProcess: processTracker.processes.contains(where: \.isRunning),
            hasDetachedInspector: inspectorStore?.detachedTabs.isEmpty == false,
            hasUnsavedInspectorEdits: inspectorStore?.hasUnsavedEdits == true,
            hasPendingAttachment: pendingAttachment.isPending
        )
    }

    var canEvictFromCache: Bool {
        cacheEligibility.canEvict
    }

    private func watchProcesses(lookingNow: Bool = false) {
        guard processWatch == nil, processTracker.processes.contains(where: \.isRunning) else { return }
        processWatchID += 1
        let id = processWatchID
        processWatch = Task { [weak self] in
            var looksNow = lookingNow
            while !Task.isCancelled {
                if !looksNow {
                    let interval: Double = self?.isOnScreen == true ? 5 : 30
                    try? await Task.sleep(for: .seconds(interval))
                }
                looksNow = false
                guard let self, !Task.isCancelled else { return }
                if Self.isInUse { await self.refreshProcesses() }
                guard self.processTracker.processes.contains(where: \.isRunning) else { break }
            }
            // A newer loop may have taken over meanwhile: leave it be.
            if self?.processWatchID == id { self?.processWatch = nil }
        }
    }

    /// The app is in use (not in the background on iPhone and iPad).
    private static var isInUse: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState != .background
        #else
        true
        #endif
    }

    /// Steps and the chip catch up: at once for a change of state, at most twice a second for
    /// output (§4).
    private func publishProcesses(force: Bool = false) {
        let wait = 0.5 - Date.now.timeIntervalSince(processesPublishedAt)
        if force || wait <= 0 {
            processesPublish?.cancel()
            processesPublish = nil
            processesPublishedAt = .now
            if processes != processTracker.processes { processes = processTracker.processes }
            updateProcessChip()
            return
        }
        guard processesPublish == nil else { return }
        processesPublish = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard let self, !Task.isCancelled else { return }
            self.processesPublish = nil
            self.publishProcesses(force: true)
        }
    }

    /// A finished process holds its check in the chip for 4 s (§5).
    private func showJustFinished(_ id: String) {
        justFinishedProcess = id
        updateProcessChip()
        justFinishedReset?.cancel()
        justFinishedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ProcessChip.finishedHold))
            guard !Task.isCancelled else { return }
            self?.justFinishedProcess = nil
            self?.updateProcessChip()
        }
    }

    /// The chip changes only when what it says does, so the composer doesn't redraw for output.
    private func updateProcessChip() {
        let chip = ProcessChip(processes: processes, justFinished: justFinishedProcess)
        if chip != processChip { processChip = chip }
        let stoppable = processes.filter(\.isRunning).map { StoppableProcess(id: $0.id, name: $0.name, isStopping: $0.isStopping) }
        if stoppable != stoppableProcesses { stoppableProcesses = stoppable }
    }

    /// A process failed: a haptic, only with the chat on screen (§8).
    private func failureFeedback() {
        #if os(iOS)
        guard isOnScreen else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    /// The Terminal showed a failed process: the chip stops counting it.
    func markProcessSeen(_ id: String) {
        guard processTracker[id]?.state == .failed, processTracker[id]?.seenFailure == false else { return }
        processTracker.markSeen(id)
        publishProcesses(force: true)
    }

    /// Clear (the Terminal's Finished): gone from this device; the gateway forgets them by itself.
    func clearFinishedProcesses() {
        let finished = Set(processTracker.processes.filter { !$0.isRunning }.map(\.id))
        guard !finished.isEmpty else { return }
        clearedProcesses.formUnion(finished)
        processTracker.remove(finished)
        publishProcesses(force: true)
    }

    /// Cleared on this device, kept with the chat so they don't come back from the gateway's list.
    private var clearedProcesses: Set<String> {
        get {
            guard let key = clearedProcessesKey else { return [] }
            return Set(UserDefaults.standard.stringArray(forKey: key) ?? [])
        }
        set {
            guard let key = clearedProcessesKey else { return }
            UserDefaults.standard.set(Array(newValue.suffix(200)), forKey: key)
        }
    }

    /// The chat's stable key: compression gives it a new session id.
    private var clearedProcessesKey: String? {
        (stableKey ?? sessionID).map { "processes.cleared.\($0)" }
    }

    /// The Bot a profile is ("engineer" → "Engineer"), for names like "Message to Engineer".
    func botTitle(_ profile: String) -> String? {
        (roster ?? gatewayRoster)?.bot(named: profile)?.title
    }

    /// The `terminal` or `message_agent` call that started a process (`tool.complete`): its step
    /// shows the process, and it names it ("Message to Engineer").
    private func linkStartedProcess(_ payload: JSONValue) {
        let name = payload["name"]?.stringValue ?? ""
        let result = payload["result"].map { $0.stringValue ?? $0.displayText }
        let tool = ToolActivity(id: payload["tool_id"]?.stringValue ?? UUID().uuidString, callID: payload["tool_id"]?.stringValue,
                                name: name, arguments: payload["args"], result: result, status: .succeeded)
        guard let id = tool.startedProcessID else { return }
        processTracker.link(id, turnID: live?.turn.id, toolCallID: tool.callID, name: tool.startedProcessName,
                            command: tool.startedCommand, started: true, botName: { self.botTitle($0) })
        publishProcesses(force: true)
        Task { await refreshProcesses() }
    }

    /// Processes the stored chat started: linked to their steps, and how they are now (an old
    /// chat's steps say "Ended" once the gateway no longer lists them).
    private func linkStoredProcesses() {
        var found = false
        for item in items {
            guard case .assistant(let turn) = item else { continue }
            for step in turn.steps {
                guard case .tool(let tool) = step, let id = tool.startedProcessID else { continue }
                processTracker.link(id, turnID: turn.id, toolCallID: tool.callID, name: tool.startedProcessName,
                                    command: tool.startedCommand, botName: { self.botTitle($0) })
                found = true
            }
        }
        guard found else { return }
        publishProcesses(force: true)
        guard !processTracker.hasListed else { return }
        // Asked once the chat is attached (`attachGatewayChat`), or now if it already is.
        needsProcessList = true
        if runtimeSessionID != nil { Task { await refreshProcesses() } }
    }

    /// Clears the goal bar (and the gateway's goal, quietly).
    func clearGoal() {
        goal = nil
        guard usesGateway, let roster = gatewayRoster else { return }
        Task {
            do {
                let runtime = try await ensureRuntime()
                _ = try await roster.request("slash.exec", ["session_id": .string(runtime), "command": .string("goal clear")])
            } catch {
                // The bar is gone here but Hermes still has the goal: say so (`docs/errors.md` §15.2).
                showBanner(Problem.goalNotCleared(gateway: gatewayName, cause: problem(error, .backend)).withoutButtons)
            }
        }
    }

    // MARK: Branching and editing (docs/chat.md §4)

    enum BranchPoint {
        /// Everything before this message (Edit and Resend).
        case before(String)
        /// Up to the end of this message's exchange (Branch from Here).
        case through(String)
    }

    /// Edit and Resend works where the gateway can branch from a point.
    var canBranchFromPoint: Bool { usesGateway && !isBotChat && !rawMessages.isEmpty }

    func beginEditing(_ entry: UserEntry) {
        editing = entry
        draftCommand = nil
        draftReferences = MessageParts.valid(entry.parts?.references ?? referenceVocabulary.references(in: entry.text), in: entry.text)
        draft = entry.text
    }

    func cancelEditing() {
        editing = nil
        draft = ""
    }

    /// Send Again: the same message as a new turn.
    func sendAgain(_ entry: UserEntry) {
        sendOrQueue(QueuedFollowUp(text: entry.text, parts: entry.parts, skills: entry.skillNames, images: images(for: entry)))
    }

    /// The one way in for a message that goes as a turn of its own from anywhere but the composer
    /// (Send Again, Talk, Send as Message, Try Again): it goes now, or waits in Up Next behind a
    /// running turn, a chat something else holds and what already waits there, never ahead of
    /// them, with its skills, mentions and attachments (`UpNext.goesNow`).
    private func sendOrQueue(_ item: QueuedFollowUp, voice: VoiceTurn? = nil) {
        let resolvedVoice = voice ?? item.voice
        let goesNow = UpNext.goesNow(turnRunning: isWorking || isFinishing || isBotTurnOpen, waitsForChat: waitsForChat,
                                     othersWaiting: queue.contains { !$0.isHeld }, queuePaused: queuePaused,
                                     isStartingFresh: holdsForFreshStart)
        guard goesNow else {
            var queued = item
            queued.voice = resolvedVoice
            waitInUpNext(queued)
            return
        }
        start(id: item.id, text: item.text, images: item.images, files: item.files, skills: item.skills, parts: item.parts, voice: resolvedVoice)
    }

    /// Last in Up Next. A call or a screen that still has a chat Archive and Start Fresh replaced
    /// hands its message to the new one.
    private func waitInUpNext(_ item: QueuedFollowUp) {
        if hasLetGo, let botName, let current = roster?.conversation(for: botName), current !== self {
            current.sendOrQueue(item)
        } else {
            animateRows { queue.append(item) }
        }
    }

    func sendWhenLoaded(_ text: String) {
        sendOnLoad = text
    }

    /// A new chat with this one's history up to a point: `session.branch` with `count` on an older
    /// gateway, a `branch` change through the last row kept under the session authority
    /// (`docs/chat.md` §4).
    func branch(at point: BranchPoint, thenSend text: String? = nil) {
        guard canBranchFromPoint, let roster = gatewayRoster else {
            branch()
            return
        }
        Task {
            do {
                // The count is from the start of the chat.
                await loadAllEarlier()
                let runtime = try await ensureRuntime()
                let stored: String
                let title: String?
                if let mutation = try await roster.sessionMutation(profile: gatewayProfile) {
                    guard let through = lastKeptMessageID(at: point) else {
                        // Nothing before the first message: that's a new chat, with the words
                        // ready to send.
                        if let workspace {
                            workspace.startNewChat()
                            if let text { workspace.draft.draft = text }
                        }
                        return
                    }
                    let result = try await mutation.apply(sessionID: runtime, operation: "branch",
                                                          payload: ["through_message_id": .number(Double(through))])
                    guard let child = result["branched_session_id"]?.stringValue else { throw Problem.undecodable(method: "session.mutate") }
                    (stored, title) = (child, nil)
                } else {
                    guard let count = visibleCount(at: point) else { return }
                    let result = try await roster.request("session.branch", [
                        "session_id": .string(runtime),
                        "count": .number(Double(count)),
                        "idempotency_key": .string(UUID().uuidString),
                        "omit_messages": .bool(true),
                    ])
                    guard let child = result["stored_session_id"]?.stringValue else { throw Problem.undecodable(method: "session.branch") }
                    (stored, title) = (child, result["title"]?.stringValue)
                }
                let parent = stableKey.flatMap { workspace?.session(forKey: $0) }
                workspace?.openBranch(storedID: stored, title: title, from: parent, thenSend: text)
            } catch {
                banner = problem(error, .backend)
                if let text { draft = text }
            }
        }
    }

    /// Where the branch ends: the rows from the start of the chat through a point.
    private func branchEnd(at point: BranchPoint) -> Int? {
        func rowID(_ index: Int) -> String { rawMessages[index].id.map { "m\($0)" } ?? "i\(index)" }
        let target: String
        switch point {
        case .before(let id), .through(let id): target = id.hasPrefix("t") ? String(id.dropFirst()) : id
        }
        guard let start = rawMessages.indices.first(where: { rowID($0) == target }) else { return nil }
        var end = start
        if case .through = point {
            // The whole exchange: up to the next message from the person.
            end = start + 1
            while end < rawMessages.count, rawMessages[end].role != "user" || rawMessages[end].displayKind == "hidden" { end += 1 }
        }
        return end
    }

    /// How many stored user / assistant rows with text the branch keeps (what `session.branch`
    /// counts).
    private func visibleCount(at point: BranchPoint) -> Int? {
        func isVisible(_ message: SessionMessage) -> Bool {
            (message.role == "user" || message.role == "assistant") && !message.content.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard let end = branchEnd(at: point) else { return nil }
        return rawMessages[..<end].filter(isVisible).count
    }

    /// The stored id of the last row the branch keeps (the authority's `through_message_id`), or
    /// nil when it keeps none.
    private func lastKeptMessageID(at point: BranchPoint) -> Int? {
        guard let end = branchEnd(at: point) else { return nil }
        return rawMessages[..<end].last(where: { $0.id != nil })?.id
    }

    /// Talk: a spoken message goes like a typed one, and steers a turn that's running. Over the
    /// gateway protocol it's a voice turn (`voice`, `docs/voice.md` §4.1). Returns `false` when it
    /// couldn't go (offline); the words are then kept as the draft.
    @discardableResult
    func sendSpoken(_ text: String, voice: VoiceTurn? = nil) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return true }
        if holdsForFreshStart {
            sendOrQueue(QueuedFollowUp(text: text), voice: voice)
            return true
        }
        if isWorking, !isStopping, !waitsForChat {
            steer(text, aside: voice?.aside)
            return true
        }
        if isWorking || isFinishing || isBotTurnOpen || waitsForChat {
            sendOrQueue(QueuedFollowUp(text: text))
            return true
        }
        let reachable = isBotChat ? roster?.isConnected == true : usesGateway || workspace?.client != nil
        guard reachable else {
            draft = draft.isEmpty ? text : draft + " " + text
            return false
        }
        sendOrQueue(QueuedFollowUp(text: text), voice: voice)
        return true
    }

    /// Submits a live-voice delegation turn WITHOUT steering any unrelated running turn. If the
    /// chat is busy, queues a tracked `QueuedFollowUp` carrying `voice` so `sendQueued` preserves
    /// `surface: "voice-live"` and `voice_aside`.
    func submitDelegatedTurn(_ text: String, voice: VoiceTurn) -> LiveDelegationBridge.SubmitOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .rejected }
        let reachable = isBotChat ? roster?.isConnected == true : usesGateway || workspace?.client != nil
        // A chat Start Fresh replaced can't follow the turn: it would run in the new one.
        guard reachable, !hasLetGo else { return .rejected }
        let item = QueuedFollowUp(text: text, voice: voice)
        let goesNow = UpNext.goesNow(turnRunning: isWorking || isFinishing || isBotTurnOpen, waitsForChat: waitsForChat,
                                     othersWaiting: queue.contains { !$0.isHeld }, queuePaused: queuePaused,
                                     isStartingFresh: holdsForFreshStart)
        guard goesNow else {
            animateRows { queue.append(item) }
            return .queued(queuedID: item.id)
        }
        start(id: item.id, text: text, images: [], files: [], voice: voice)
        if let liveID = live?.turn.id { return .started(turnID: liveID) }
        return .submittedWithoutID
    }

    /// Exact `QueuedFollowUp.id` promoted into the current `live?.turn.id` by `sendQueued`, so
    /// `LiveDelegationBridge` never confuses an unrelated typed turn of equal text with a promoted
    /// queued delegation.
    private(set) var lastPromotedQueuedID: UUID?
    private(set) var lastPromotedTurnID: String?
    /// Explicit mapping from promoted `QueuedFollowUp.id` to the turn id it started, preserved
    /// through settlement so promoted fast-settled turns match by UUID.
    private(set) var promotedQueuedTurns: [UUID: String] = [:]
    /// Queued item ids explicitly removed/withdrawn from Up Next without promotion.
    private(set) var withdrawnQueuedIDs: Set<UUID> = []
    /// Resolved outcomes for owned voice `session.redirect` calls, keyed strictly by each
    /// redirect's unique `UUID` token. Typed redirects never receive a voice token and never
    /// populate this dictionary, so `LiveDelegationBridge` never collides with typed follow-ups.
    private(set) var redirectResolutions: [UUID: LiveDelegationBridge.RedirectResolution] = [:]
    /// Explicit mapping from a gateway-held voice redirect token to the live turn id promoted by
    /// `takeExpectedFromGateway`, preserving envelope boundaries when multiple held envelopes exist.
    private(set) var promotedHeldTurns: [UUID: String] = [:]
    /// Gateway-held voice redirect tokens purged without running (legacy Stop `giveBackClearedByStop`,
    /// attach drop, or carry-over timeout) so `LiveDelegationBridge` terminates the consult cleanly.
    private(set) var withdrawnHeldTokens: Set<UUID> = []
    /// Provisional `"live-..."` turn ids from `submitDelegatedTurn` that `hermesTook` repurposed
    /// (for example `.queuedBehindTurn` behind another device's running turn), so
    /// `LiveDelegationBridge` retires ownership and tracks the correlated gateway-held ask instead.
    private(set) var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
    /// Provisional `"live-..."` turn ids where a deferred voice Cancel could not be confirmed
    /// after a lost submit receipt (neither `inflightUser` nor `queuedHead` matched).
    private(set) var unconfirmedCancelledTurnIDs: Set<String> = []
    /// Live-to-stored row identity aliases handed over on settlement (`rowAliases`), exposed read-only
    /// for `TalkSession.delegationSnapshot`.
    var turnRowAliases: [String: String] { rowAliases }
    /// In-flight `session.redirect` tasks keyed by their unique token so `stop()`,
    /// `stopOwnedTurn(id:)`, and `cancelOwnedRedirects(forTurnID:delegationID:)` invalidate them
    /// immediately before `correctionGeneration` or a late RPC can enqueue work or mutate a new turn.
    @ObservationIgnored private var pendingRedirects = LiveRedirectTasks()
    @ObservationIgnored private var activeVoiceDelegationID: String?
    /// Production voice turn ownership and pre-receipt deferral gate (`VoiceTurnControl`).
    @ObservationIgnored private var voiceTurnControl = VoiceTurnControl()
    /// Proven head envelope reserved during a `hasLive == true` reconnect so catch-up replay can
    /// settle the finished predecessor without dropping or withdrawing its voice control token.
    @ObservationIgnored private var pendingAttachPromotion: VoiceHeldTurnCoordinator.PendingAttachPromotion<QueuedFollowUp>?
    /// True after a reconnect or failed attach while `gatewayHeld` is non-empty, until a snapshot
    /// positively identifies the running turn or reconciles the queue. Prevents event/approval
    /// remote starts from blindly applying a stale voice Cancel/Steer to an unidentified turn.
    @ObservationIgnored private var gatewayQueueUncertain = false

    func consumeUnconfirmedCancel(turnID: String) {
        unconfirmedCancelledTurnIDs.remove(turnID)
    }

    func clearUnconfirmedCancels() {
        unconfirmedCancelledTurnIDs.removeAll()
    }

    private func dropDeferredRedirects(_ tokens: [UUID]) {
        for token in tokens {
            redirectResolutions[token] = .dropped
        }
    }

    private func markHeldTokensWithdrawn(_ tokens: some Sequence<UUID>) {
        var dropped: [UUID] = []
        for token in tokens {
            withdrawnHeldTokens.insert(token)
            dropped.append(contentsOf: voiceTurnControl.withdrawHeldToken(token))
        }
        dropDeferredRedirects(dropped)
    }

    /// Persists voice cancellation intent for a gateway-held ask/correction token inside
    /// `ConversationModel` so even after `TalkSession.end()` tears down `LiveDelegationBridge`,
    /// promoting that held token stops the successor turn immediately instead of letting it run.
    func markVoiceHeldTokenCancelled(_ token: UUID) {
        dropDeferredRedirects(voiceTurnControl.markHeldTokenCancelled(token))
        if let liveID = live?.turn.id, promotedHeldTurns[token] == liveID {
            if voiceTurnControl.requestStop(
                turnID: liveID,
                currentLiveTurnID: live?.turn.id,
                isRemoteTurn: isRemoteTurn,
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
            ) == .stopNow {
                stop(voiceOnlyRedirects: true)
            }
        }
    }

    private func applyConfirmedVoiceTurn(id: String) {
        executeConfirmedVoiceActions(voiceTurnControl.confirmSubmit(turnID: id), turnID: id)
    }

    private func executeConfirmedVoiceActions(_ actions: VoiceTurnControl.ConfirmationActions, turnID id: String) {
        if actions.shouldStop {
            if live?.turn.id == id { stop(voiceOnlyRedirects: true) }
            return
        }
        for deferred in actions.deferredRedirects {
            redirect(deferred.text, aside: deferred.aside, delegationID: deferred.delegationID,
                     isDelegatedVoice: true, redirectToken: deferred.token)
        }
    }

    /// Redirects ONLY the delegated turn `id` with `voice_aside` (never an unrelated running turn),
    /// bound to `delegationID` and a unique correlation token so cancelling the delegation
    /// invalidates the in-flight redirect and typed redirects never share its resolution slot.
    /// Defers dispatch while a provisional gateway submit awaits its `prompt.submit` receipt, and
    /// permits steering a proven promoted voice successor even when `isRemoteTurn` is true.
    func redirectOwnedTurn(id: String, delegationID: String?, text: String, aside: VoiceAside) -> LiveDelegationBridge.RedirectOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = UUID()
        switch voiceTurnControl.requestRedirect(
            turnID: id,
            token: token,
            text: text,
            aside: aside,
            delegationID: delegationID,
            currentLiveTurnID: live?.turn.id,
            isRemoteTurn: isRemoteTurn,
            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
            isWorking: isWorking,
            isStopping: isStopping,
            waitsForChat: waitsForChat
        ) {
        case .reject:
            return .rejected
        case .deferUntilConfirmed:
            if let delegationID { activeVoiceDelegationID = delegationID }
            return .redirected(token: token, successorID: nil)
        case .dispatchNow:
            redirect(text, aside: aside, delegationID: delegationID, isDelegatedVoice: true, redirectToken: token)
            let successor = live?.turn.id
            return .redirected(token: token, successorID: successor == id ? nil : successor)
        }
    }

    /// Cancels and invalidates any in-flight voice `session.redirect` tasks matching `turnID`
    /// and/or `delegationID` so neither a `CancellationError` nor a late RPC result can restart work
    /// or mutate a subsequent live turn. Typed redirects are left untouched.
    func cancelOwnedRedirects(forTurnID turnID: String?, delegationID: String?) {
        cancelPendingRedirects(forTurnID: turnID, delegationID: delegationID, voiceOnly: true)
    }

    private func cancelPendingRedirects(forTurnID turnID: String?, delegationID: String?, voiceOnly: Bool) {
        if let delegationID, activeVoiceDelegationID == delegationID {
            activeVoiceDelegationID = nil
        }
        dropDeferredRedirects(voiceTurnControl.cancelDeferredRedirects(forTurnID: turnID, delegationID: delegationID))
        let cancelled = pendingRedirects.cancel(forTurnID: turnID, delegationID: delegationID, voiceOnly: voiceOnly)
        for pending in cancelled where pending.isDelegatedVoice {
            redirectResolutions[pending.id] = .dropped
        }
    }

    /// Updates an owned queued delegation item in place while it is still waiting in `queue`,
    /// preserving its `QueuedFollowUp.id` and `VoiceTurn` metadata so a subsequent cancel withdraws
    /// the whole ask cleanly without leaving an earlier queued entry behind.
    func updateQueued(id: UUID, text: String, aside: VoiceAside) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = queue.firstIndex(where: { $0.id == id }) else { return false }
        animateRows {
            queue[index].text = trimmed
            if var voice = queue[index].voice {
                voice.aside = aside
                queue[index].voice = voice
            } else {
                queue[index].voice = VoiceTurn(isVoiceTurn: false, context: "", aside: aside)
            }
        }
        return true
    }

    /// Stops ONLY the delegated turn `id` (never an unrelated running turn) and invalidates ONLY
    /// delegated voice redirects bound to `id` / the active delegation, leaving any concurrent
    /// typed `Redirect` untouched so its text is preserved or reconciled cleanly. Defers stop while
    /// a provisional gateway submit awaits its `prompt.submit` receipt so another device's turn is
    /// never interrupted, and permits stopping a proven promoted voice successor.
    func stopOwnedTurn(id: String) {
        cancelOwnedRedirects(forTurnID: id, delegationID: activeVoiceDelegationID)
        switch voiceTurnControl.requestStop(
            turnID: id,
            currentLiveTurnID: live?.turn.id,
            isRemoteTurn: isRemoteTurn,
            promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
        ) {
        case .stopNow:
            stop(voiceOnlyRedirects: true)
        case .deferUntilConfirmed, .reject:
            return
        }
    }

    var queuedTurnIDs: Set<UUID> { Set(queue.map(\.id)) }

    /// Removes ONLY the queued turn with `id` (live voice cancel).
    func withdrawQueued(id: UUID) {
        withdrawnQueuedIDs.insert(id)
        guard queue.contains(where: { $0.id == id }) else { return }
        animateRows { queue.removeAll { $0.id == id } }
    }

    /// A voice message (`docs/voice.md` §2): the transcript is what Hermes reads. Over the gateway
    /// protocol the recording goes with it (`file.attach`, named `voice-<uuid>.m4a`), so every
    /// device can play it; the API server has no upload, so there it's the transcript alone. While
    /// Hermes works it waits for the next turn, like any message with a file (a recording can't
    /// steer). With no transcript it shows as audio at once, and the gateway's words fill it in
    /// before the prompt goes (`gatewayWords`).
    func sendVoiceMessage(transcript: String, recording: URL) {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        var files: [FileAttachment] = []
        if usesGateway, let data = try? Data(contentsOf: recording) {
            files = [FileAttachment(name: recording.lastPathComponent, data: data)]
        } else {
            try? FileManager.default.removeItem(at: recording)
        }
        guard !text.isEmpty || !files.isEmpty else { return }
        if isWorking || isFinishing || isBotTurnOpen || waitsForChat || holdsForFreshStart {
            waitInUpNext(QueuedFollowUp(text: text, files: files))
            return
        }
        start(text: text, images: [], files: files)
        ChatSounds.play(.sent)
    }

    /// The reply being written right now, if a turn is running or just finished.
    var liveTurn: AssistantTurn? {
        guard var row = liveRow else { return nil }
        // What the person answered here stays next to the question while the reply runs.
        let answered = turnQuestions
        if !answered.isEmpty { row.questions += answered }
        return row
    }

    /// What the turn whose row folds by `key` did to files (`docs/chat.md` §1): the running one's
    /// from its mirror, a stored one's from its steps. Once stored, the stored copy wins: it has
    /// each call's arguments and full result, which live events don't carry.
    func changes(forTurn key: String) -> TurnChanges? {
        if isWorking, let liveChanges, liveChanges.key == key { return liveChanges.changes }
        for item in items.reversed() {
            if case .assistant(let turn) = item, turn.changesKey == key { return TurnChanges.of(turn) }
        }
        return liveChanges?.key == key ? liveChanges?.changes : nil
    }

    /// The newest turn that changed files, by its key.
    var latestChangesKey: String? {
        if let liveChanges, !liveChanges.changes.isEmpty { return liveChanges.key }
        for item in items.reversed() {
            if case .assistant(let turn) = item, !TurnFileEdits.paths(in: turn).isEmpty { return turn.changesKey }
        }
        return nil
    }

    /// The newest reply in the chat.
    var latestAssistantTurn: AssistantTurn? {
        for item in rows.reversed() {
            if case .assistant(let turn) = item { return turn }
        }
        return nil
    }

    func dismissAside(_ aside: Aside) {
        asides.removeAll { $0.id == aside.id }
    }

    // MARK: Sending while Hermes works (docs/follow-ups.md)

    /// Sends what's in the field while a turn runs, the way `mode` says (the chip's pick, or the
    /// default). Editing a queued message, Send puts it back in its place.
    func sendFollowUp(_ mode: FollowUpMode? = nil) {
        guard editingQueued != nil || canSendFollowUp, !holdsForFreshStart else { return }
        let route = composerRoute
        var parts = draftParts
        addTypedReferences(to: &parts)
        let images = attachments
        let documents = files
        guard !parts.body.isEmpty || !images.isEmpty || !documents.isEmpty else { return }
        // The quotes go with it whichever way it goes; Steer and Redirect take text, so they
        // carry them as block quotes in front of the words.
        applyQuotes(to: &parts)
        var picked = mode.flatMap { availableFollowUpModes.contains($0) ? $0 : nil } ?? followUpMode
        if !isWorking { picked = .sendNext } // only a queued message being edited gets here idle
        // The message before it hasn't reached Hermes yet: there's no turn to steer, so it's next.
        if delivery != nil { picked = .sendNext }
        // Whole-message skills cannot ride Steer, Redirect, Ask Aside, or Background: queue one
        // message with its skills intact for the next turn.
        if !parts.skills.isEmpty { picked = .sendNext }
        draft = ""
        draftReferences = []
        attachments = []
        files = []
        skills = []
        followUpPick = nil
        let item = QueuedFollowUp(
            id: editingQueued?.original.id ?? UUID(), text: parts.body, parts: parts.hasStructure ? parts : nil,
            skills: parts.skills, images: images, files: documents
        )
        if editingQueued != nil {
            editingQueued = nil
            restoreStashedDraft()
            if picked == .sendNext {
                // Saved in its own place, so its number stays (§4b).
                queue = UpNext.saving(item, in: queue)
                drainQueueIfIdle()
                return
            }
            // Picked another mode while editing: it goes now, that way, instead, and leaves Up Next.
            queue.removeAll { $0.id == item.id }
        }
        switch picked {
        case .sendNext where route == .message(.approvalFirst):
            // Hermes takes nothing before the approval: first in Up Next, and its row says why.
            var held = item
            held.note = .sendsNextInstead(.waitsOnApproval)
            let before = queue.prefix { $0.note?.sendsNext == true }.count
            animateRows { queue.insert(held, at: before) }
        case .sendNext:
            queue.append(item)
        case .steer, .redirect:
            if item.hasAttachments || !item.skills.isEmpty {
                // Hermes can only steer with text: anything else waits for the next turn.
                holdForNextTurn(item)
            } else if picked == .steer {
                // While a question waits, Hermes reads it only after the answer
                // (`followUpBubbleAfterAnswer`).
                steer(item.text, whileQuestionWaits: route != .none && route != .message(.approvalFirst))
            } else {
                redirect(item.text)
            }
        case .askAside:
            askAside(item.text)
        case .background:
            runInBackground(item.text)
        }
    }

    /// Steer: Hermes reads the note after the step it's on and keeps going (`session.steer`). It
    /// only ever goes into the running turn; when that turn can't take it, it goes as the next
    /// message instead, in Up Next (`SteerOutcome`, `docs/chat.md` §4c).
    private func steer(_ text: String, whileQuestionWaits: Bool = false, aside: VoiceAside? = nil) {
        let record = addSteer(text, whileQuestionWaits: whileQuestionWaits)
        if turnUsesGateway, gatewayRoster != nil {
            Task { [weak self] in
                // Mid re-attach (the socket dropped): the note goes once the chat is attached again.
                let deadline = Date.now.addingTimeInterval(40)
                while self?.runtimeSessionID == nil, self?.isWorking == true, Date.now < deadline, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard let self else { return }
                guard let roster = gatewayRoster, let runtime = runtimeSessionID, isWorking else {
                    // It never went: the turn ended, or the chat isn't attached again yet.
                    settleSteer(record, .nextMessage, reason: sendsNextReason(for: nil))
                    return
                }
                let turnID = live?.turn.id
                var result: JSONValue?
                var failure: (any Error)?
                do {
                    result = try await roster.correct("session.steer", sessionID: runtime, profile: gatewayProfile, text: text, aside: aside) {
                        try await self.correctionGeneration(for: turnID, runtime: runtime)
                    }
                } catch {
                    failure = error
                }
                let compacting = live?.isCompacting == true
                settleSteer(record, SteerOutcome.steer(result: result, error: failure, compacting: compacting), reason: sendsNextReason(for: failure))
            }
        } else if let runID = live?.runID, let client = workspace?.client {
            Task {
                var failure: (any Error)?
                do {
                    try await client.steerRun(runID: runID, text: text)
                } catch {
                    failure = error
                }
                settleSteer(record, SteerOutcome.apiServer(error: failure), reason: sendsNextReason(for: failure))
            }
        } else {
            settleSteer(record, .nextMessage, reason: sendsNextReason(for: nil))
        }
    }

    /// Why a steer the running turn couldn't take goes as the next message instead, for its row.
    private func sendsNextReason(for failure: (any Error)?) -> SendsNextReason {
        SendsNextReason.steer(error: failure, turnRunning: isWorking, waitingForApproval: live?.turn.state == .waitingForApproval,
                              runQueued: runWaitsInQueue, attached: runtimeSessionID != nil || live?.runID != nil)
    }

    /// What Hermes did with a steer or a redirect sent while a tool ran (`SteerOutcome`).
    private func settleSteer(_ id: String, _ outcome: SteerOutcome, reason: SendsNextReason) {
        switch outcome {
        case .accepted, .redirected:
            break // the next step after this one reads it
        case .unknown:
            // The answer was lost and Hermes may have read it: it stays waiting, and the stored
            // turn says whether it was read (`settleSteers`). Never sent again by itself; after
            // 30 seconds its caption says there's been no word (`docs/errors.md` §8.5).
            steerNoWord[id]?.cancel()
            steerNoWord[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { return }
                steerNoWord[id] = nil
                guard let index = followUps.firstIndex(where: { $0.id == id }),
                      followUps[index].state == .steerWaiting else { return }
                followUps[index].noWordFrom = gatewayName
            }
        case .heldByHermes:
            guard let record = followUps.first(where: { $0.id == id }) else { return }
            animateRows {
                followUps.removeAll { $0.id == id }
                holdOnGateway(record.text)
            }
        case .nextMessage:
            sendsNextInstead(id, reason: reason)
        }
    }

    /// The running turn couldn't take the steer (it ended, its agent was still being built, it
    /// waits on an approval, or the chat never came back while it waited): it goes as the next
    /// message, first in Up Next, and its row says so.
    private func sendsNextInstead(_ id: String, reason: SendsNextReason) {
        guard let index = followUps.firstIndex(where: { $0.id == id }), followUps[index].isPending else { return }
        let record = followUps[index]
        armedSteers.removeAll { $0 == id }
        let before = queue.prefix { $0.note?.sendsNext == true }.count
        animateRows {
            followUps.remove(at: index)
            queue.insert(QueuedFollowUp(text: record.text, note: .sendsNextInstead(reason)), at: before)
        }
        drainQueueIfIdle()
    }

    @discardableResult
    private func addSteer(_ text: String, turnID: String? = nil, state: FollowUpRecord.State? = nil,
                          wasRedirect: Bool = false, answerLost: Bool = false, whileQuestionWaits: Bool = false) -> String {
        let resolvedTurnID = turnID ?? live?.turn.id
        let resolvedState = state ?? (isWorking ? .steerWaiting : .steerMissed)
        let record = FollowUpRecord(text: text, state: resolvedState, turnID: resolvedTurnID,
                                    wasRedirect: wasRedirect, answerLost: answerLost, whileQuestionWaits: whileQuestionWaits)
        animateRows { followUps.append(record) }
        return record.id
    }

    /// Fallback for a steer being read (Hermes has no event for it): a step finishing arms the
    /// steers waiting then, and whatever Hermes does next shows it has read them.
    private func trackSteers(_ event: TurnEvent) {
        guard let live else { return }
        switch event {
        case .toolFinished:
            for record in followUps where LiveRedirectGuard.canAttributeSteer(
                isWaiting: record.state == .steerWaiting,
                recordTurnID: record.turnID,
                liveTurnID: live.turn.id
            ) && !armedSteers.contains(record.id) {
                armedSteers.append(record.id)
            }
        case .toolStarted, .textDelta, .reasoning, .subagentStarted:
            readArmedSteers() // the final text isn't a step: a stop ends with it too
        case .commentary(_, let alreadyStreamed) where !alreadyStreamed:
            readArmedSteers()
        default:
            break
        }
    }

    /// The armed steers move into the turn, read after the steps so far (`steerStep`).
    private func readArmedSteers() {
        guard !armedSteers.isEmpty, let live else { return }
        let read = armedSteers.compactMap { id in
            followUps.first {
                $0.id == id && LiveRedirectGuard.canAttributeSteer(
                    isWaiting: $0.state == .steerWaiting,
                    recordTurnID: $0.turnID,
                    liveTurnID: live.turn.id
                )
            }
        }
        armedSteers = []
        guard !read.isEmpty else { return }
        let afterStep = live.turn.steps.count
        let ids = Set(read.map(\.id))
        animateRows {
            for record in read {
                self.live?.turn.steers.append(SteerNote(id: record.id, text: record.text, afterStep: afterStep, timestamp: .now))
            }
            followUps.removeAll { ids.contains($0.id) }
        }
    }

    /// Redirect: stops what Hermes is doing and changes course (`session.redirect`).
    /// Tracked and bound to `(turnID, runtime, delegationID)` via `LiveRedirectGuard` so a cancel
    /// before `correctionGeneration` or a late RPC after another turn starts never restarts work or
    /// mutates a later turn.
    private func redirect(_ text: String, aside: VoiceAside? = nil, delegationID: String? = nil,
                          isDelegatedVoice: Bool = false, redirectToken: UUID? = nil) {
        let turnID = live?.turn.id
        let capturedBaseline = turnBaseline?.turnID == turnID ? turnBaseline?.newest : newestBeforeTurn
        let token = redirectToken ?? UUID()
        guard turnUsesGateway, let roster = gatewayRoster, let runtime = runtimeSessionID else {
            steer(text, aside: aside)
            if isDelegatedVoice { redirectResolutions[token] = .stayedOnSameTurn }
            return
        }
        let existingVoice = turnVoice
        let pending = turnID.map {
            LiveRedirectGuard.Pending(
                id: token,
                turnID: $0,
                runtime: runtime,
                delegationID: delegationID,
                isDelegatedVoice: isDelegatedVoice
            )
        }
        if isDelegatedVoice { activeVoiceDelegationID = delegationID }
        let task = Task { [weak self] in
            defer {
                self?.pendingRedirects.finish(token)
            }
            var result: JSONValue?
            var failure: (any Error)?
            do {
                result = try await roster.correct(
                    "session.redirect",
                    sessionID: runtime,
                    profile: self?.gatewayProfile,
                    text: text,
                    aside: aside,
                    validateBeforeSend: { [weak self] in
                        guard let self, !Task.isCancelled else {
                            return false
                        }
                        guard let pending else { return !self.isStopping && self.runtimeSessionID == runtime }
                        if pending.isDelegatedVoice,
                           !self.voiceTurnControl.canControl(
                               turnID: pending.turnID,
                               currentLiveTurnID: self.live?.turn.id,
                               isRemoteTurn: self.isRemoteTurn,
                               promotedVoiceTurnIDs: Set(self.promotedHeldTurns.values)
                           ) {
                            return false
                        }
                        return LiveRedirectGuard.canDispatch(
                            wasCancelled: false,
                            pending: pending,
                            currentLiveTurnID: self.live?.turn.id,
                            currentLiveIsFinished: self.live?.isFinished ?? true,
                            currentRuntime: self.runtimeSessionID,
                            activeDelegationID: self.activeVoiceDelegationID,
                            isStopping: self.isStopping
                        )
                    }
                ) {
                    guard let self else { throw CancellationError() }
                    return try await self.correctionGeneration(for: turnID, runtime: runtime)
                }
            } catch {
                failure = error
            }
            guard let self else { return }
            let outcome = SteerOutcome.redirect(result: result, error: failure)
            let wasCancelled = Task.isCancelled
            let action: LiveRedirectGuard.Action
            if let pending {
                let hasRunningTool = self.live?.turn.steps.contains(where: {
                    if case .tool(let tool) = $0 { tool.status == .running } else { false }
                }) == true
                action = LiveRedirectGuard.resolve(
                    outcome: outcome,
                    wasCancelled: wasCancelled,
                    pending: pending,
                    currentLiveTurnID: self.live?.turn.id,
                    currentLiveIsFinished: self.live?.isFinished ?? true,
                    currentRuntime: self.runtimeSessionID,
                    activeDelegationID: self.activeVoiceDelegationID,
                    isStopping: self.isStopping,
                    hasRunningTool: hasRunningTool
                )
            } else {
                action = wasCancelled ? .drop : .enqueueFallback
            }
            let fallbackVoice = LiveRedirectGuard.fallbackVoice(
                isDelegatedVoice: isDelegatedVoice,
                existingVoice: existingVoice,
                aside: aside
            )
            switch action {
            case .drop:
                if isDelegatedVoice { self.redirectResolutions[token] = .dropped }
                return
            case .addSteer(let answerLost, let targetTurnID):
                let state: FollowUpRecord.State = (self.live?.turn.id == targetTurnID && self.isWorking) ? .steerWaiting : .steerMissed
                self.addSteer(text, turnID: targetTurnID, state: state, wasRedirect: true, answerLost: answerLost)
                if isDelegatedVoice { self.redirectResolutions[token] = .stayedOnSameTurn }
            case .reconcileSupersededTurn(let capturedTurnID, let answerLost):
                let storedSteers = Set(self.items.flatMap { item -> [String] in
                    guard case .assistant(let turn) = item,
                          turn.id == capturedTurnID || self.displayID(for: item) == capturedTurnID else { return [] }
                    return turn.steers.map(\.text)
                })
                let storedSince = Set(self.rawMessages.filter { message in
                    message.role == "user" && !message.isWaitingInQueue && (message.id ?? 0) > (capturedBaseline ?? Int.max)
                }.map(\.content.text).dropFirst())
                switch LiveRedirectGuard.reconcileSuperseded(
                    text: text,
                    capturedTurnID: capturedTurnID,
                    currentLiveTurnID: self.live?.turn.id,
                    storedSteersForCapturedTurn: storedSteers,
                    storedUserMessagesAfterBaseline: storedSince
                ) {
                case .alreadyInTranscript:
                    break
                case .waitForCapturedTurn(let id):
                    self.addSteer(text, turnID: id, state: .steerWaiting, wasRedirect: true, answerLost: answerLost)
                case .recordMissed(let id):
                    self.addSteer(text, turnID: id, state: .steerMissed, wasRedirect: true, answerLost: answerLost)
                }
                if isDelegatedVoice { self.redirectResolutions[token] = .dropped }
            case .changeCourse:
                let resolution = self.changeCourse(text, fallbackVoice: fallbackVoice)
                if isDelegatedVoice { self.redirectResolutions[token] = resolution }
            case .holdOnGateway:
                self.animateRows {
                    self.holdOnGateway(text, voiceRedirectToken: isDelegatedVoice ? token : nil)
                }
                if isDelegatedVoice { self.redirectResolutions[token] = .heldByHermes }
            case .enqueueFallback:
                // The reply ended first, or Hermes refused it: it goes as the next message.
                let before = self.queue.prefix { $0.note?.sendsNext == true }.count
                let fallback = QueuedFollowUp(text: text, note: .sendsNextInstead(self.sendsNextReason(for: failure)), voice: fallbackVoice)
                self.animateRows { self.queue.insert(fallback, at: before) }
                if isDelegatedVoice { self.redirectResolutions[token] = .queuedFallback(queuedID: fallback.id) }
                self.drainQueueIfIdle()
            }
        }
        if let pending {
            pendingRedirects.track(task, for: pending)
        }
    }

    /// What Hermes was doing, for "Stopped while …".
    private var currentActivity: String? {
        guard let live else { return nil }
        if case .tool(let tool)? = live.turn.steps.last, tool.status == .running {
            return ToolDescriptor.describe(tool.name).activeTitle.lowercased()
        }
        return live.pendingText.isEmpty ? String(localized: "thinking") : String(localized: "writing")
    }

    /// A redirect landed: the work so far stays as it was, a mark says where it changed course,
    /// then the redirect and the work that follows it (Hermes keeps them as these rows too).
    @discardableResult
    private func changeCourse(_ text: String, fallbackVoice: VoiceTurn? = nil) -> LiveDelegationBridge.RedirectResolution {
        guard let current = live, !current.isFinished else {
            let fallback = QueuedFollowUp(text: text, voice: fallbackVoice)
            queue.insert(fallback, at: 0)
            drainQueueIfIdle()
            return .queuedFallback(queuedID: fallback.id)
        }
        let caption = FollowUpCaption.redirect(stoppedWhile: currentActivity)
        var part = current.snapshot
        part.state = .complete
        part.finishedAt = .now
        let entry = UserEntry(id: "local-\(UUID().uuidString)", text: text, timestamp: .now)
        userCaptions[entry.id] = caption
        captionsByText[text] = caption
        var next = LiveTurn(id: "live-\(UUID().uuidString)", sessionID: current.sessionID)
        if let runID = current.runID { next.apply(SequencedTurnEvent(seq: nil, event: .runStarted(runID: runID))) }
        armedSteers = []
        // Still one turn on screen: its stored rows start where they did.
        if let baseline = turnBaseline { turnBaseline = (next.turn.id, baseline.newest, baseline.rows) }
        animateRows {
            redirectedParts += [.assistant(part), .user(entry)]
            redirects += 1
            live = next
            for index in followUps.indices where followUps[index].turnID == current.turn.id {
                followUps[index].turnID = next.turn.id
            }
        }
        voiceTurnControl.advanceConfirmedTurn(from: current.turn.id, to: next.turn.id)
        return .succeeded(successorTurnID: next.turn.id)
    }

    /// Images, files and skills can't be steered: the gateway holds the message for the next turn
    /// (`prompt.submit {queued: true}`); over the API server it waits in the app's queue.
    private func holdForNextTurn(_ item: QueuedFollowUp) {
        guard turnUsesGateway, item.skills.isEmpty, let roster = gatewayRoster else {
            queue.append(item)
            return
        }
        holdOnGateway(item.line, item: item)
        Task {
            var staged = StagedImages()
            var stagedOn: String?
            var sent = false
            do {
                let runtime = try await ensureRuntime()
                guard try await roster.allowsPromptPhotos(item.images.count) else {
                    expectedFromGateway.removeAll { $0.text == item.line }
                    var held = item
                    held.isHeld = true
                    animateRows {
                        gatewayHeld.release(item.line)
                        queue.append(held)
                    }
                    refusedNotice = RefusedNotice(problem: problem(PromptSubmitContract.photoLimitRefusal), heldItemID: held.id)
                    return
                }
                stagedOn = runtime
                for (index, image) in item.images.enumerated() {
                    staged.staged(try await roster.request("image.attach_bytes", mediaParams(runtime: runtime, [
                        "content_base64": .string(image.jpegData.base64EncodedString()),
                        "filename": .string("image-\(index + 1).jpg"),
                    ])))
                }
                if !item.images.isEmpty, let key = stableKey {
                    workspace?.imageStore.remember(item.images, conversation: key, text: item.text)
                }
                var references: [String] = []
                for file in item.files {
                    references.append(try await attach(file, runtime: runtime, roster: roster, staged: &staged))
                }
                let prompt = ([item.text] + references).filter { !$0.isEmpty }.joined(separator: "\n")
                await announceClient(runtime: runtime, text: prompt, roster: roster)
                sent = true
                // Its own id, so Hermes knows it again if it already has it; a stale session is
                // resumed and the message sent again, once.
                let submit = PromptSubmitContract(sessionID: runtime, text: prompt, queued: true,
                                                  submissionID: item.id.uuidString, profile: gatewayProfile,
                                                  images: staged)
                let result = try await PromptSubmitContract.submittingOnce(submit) { submit in
                    try await roster.submitPrompt(submit)
                } resume: {
                    runtimeSessionID = nil
                    return try await ensureRuntime()
                }
                if SubmitAnswer(result: result).startedItsTurn {
                    // The reply had ended: it started a turn of its own.
                    animateRows { _ = gatewayHeld.release(item.line) }
                }
            } catch {
                if sent, SendFailure.overSocket(error) == .mayHaveArrived {
                    // The answer was lost: Hermes may hold it, so it stays in the tray, never sent
                    // again by itself (its turn, or the next attach, says what became of it).
                    return
                }
                // Hermes didn't take it: its photos would ride on the next message (`StagedImages`).
                if let stagedOn, StagedImages.takeBack(after: error, promptSent: sent) {
                    await takeBack(staged, runtime: stagedOn, roster: roster)
                }
                // It stays on this device and goes when the reply is done, and its row says why
                // (`docs/errors.md` §8.5 follow.holdSilent).
                expectedFromGateway.removeAll { $0.text == item.line }
                var kept = item
                kept.note = .keptOnDevice(cause: Problem.shortCause(of: problem(error, .backend)))
                animateRows {
                    gatewayHeld.release(item.line)
                    queue.append(kept)
                }
            }
        }
    }

    /// Takes back photos staged for a prompt Hermes didn't take (`image.detach`): Hermes keeps them
    /// for whichever prompt comes next.
    private func takeBack(_ staged: StagedImages, runtime: String, roster: BotRoster) async {
        // Hermes 1.0's session authority has no `image.detach` (a call would come back "session not
        // found"): photos it staged stay with this connection until its next message.
        guard !staged.paths.isEmpty, (try? await roster.sessionAuthority()) != true else { return }
        for path in staged.paths {
            _ = await quietRead(roster, "image.detach", mediaParams(runtime: runtime, ["path": .string(path)]))
        }
    }

    /// An upload's params: the chat's runtime and its Bot, so the session authority routes it to the
    /// connection that resumed the chat, as it does the message (`docs/composer.md` §2).
    private func mediaParams(runtime: String, _ fields: [String: JSONValue]) -> [String: JSONValue] {
        var params = fields
        params["session_id"] = .string(runtime)
        if let gatewayProfile { params["profile"] = .string(gatewayProfile) }
        return params
    }

    /// A message the gateway holds: shown in the tray until its turn starts. `item` is the whole
    /// message, given back if Hermes drops it (Stop).
    private func holdOnGateway(_ text: String, item: QueuedFollowUp? = nil, voiceRedirectToken: UUID? = nil) {
        // Words alone join Hermes's head envelope; photos, files and skills are envelopes of their own.
        // `after`: where the turn they wait behind starts, should Hermes drop them while away.
        gatewayHeld.hold(text, item: item, isTextOnly: item.map { !$0.hasAttachments && $0.skills.isEmpty } ?? true,
                         after: turnBaseline?.newest ?? newestBeforeTurn, voiceRedirectToken: voiceRedirectToken)
        captionsByText[text] = .fromQueue
        expectedFromGateway.append(ExpectedGatewayTurn(text: text, kind: .fromQueue, voiceRedirectToken: voiceRedirectToken))
    }

    /// Ask Aside: a side question answered while the turn keeps going (`prompt.btw`).
    private func askAside(_ text: String) {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID else {
            // No live chat to ask beside: it goes as the next message, and its row says so.
            animateRows { queue.append(QueuedFollowUp(text: text, note: .sendsNextInstead(.noAside))) }
            return
        }
        Task {
            do {
                let result = try await roster.request("prompt.btw", ["session_id": .string(runtime), "text": .string(text)])
                let id = result["task_id"]?.stringValue ?? UUID().uuidString
                asides.append(Aside(id: id, question: text, answer: nil))
            } catch {
                // The draft is back, so asking aside again is the retry; Try Again would send it
                // as a plain message (`docs/errors.md` §8.5 follow.asideFailed).
                showBanner(problem(error, .backend).withoutButtons)
                restoreUnsent(text)
            }
        }
    }

    /// Run in Background: another Hermes works on it (`prompt.background`); the answer lands here.
    private func runInBackground(_ prompt: String) {
        guard let roster = gatewayRoster else {
            // Over the API server nothing runs beside the chat: it goes as the next message
            // instead of being dropped, and its row says so.
            animateRows { queue.append(QueuedFollowUp(text: prompt, note: .sendsNextInstead(.noBackground))) }
            return
        }
        var record = FollowUpRecord(text: prompt, state: .background(answer: nil), turnID: nil)
        followUps.append(record)
        Task {
            do {
                let runtime = try await ensureRuntime()
                let result = try await roster.request("prompt.background", ["session_id": .string(runtime), "text": .string(prompt)])
                record.taskID = result["task_id"]?.stringValue
                if let index = followUps.firstIndex(where: { $0.id == record.id }) { followUps[index].taskID = record.taskID }
                if let id = record.taskID { backgroundPrompts[id] = prompt }
            } catch {
                followUps.removeAll { $0.id == record.id }
                showBanner(problem(error, .backend).withoutButtons)
                restoreUnsent(prompt)
            }
        }
    }

    /// `background.complete`: the started line becomes the answer's card.
    private func finishBackground(taskID: String, answer: String) -> Bool {
        guard let index = followUps.firstIndex(where: { $0.taskID == taskID }) else { return false }
        followUps[index].state = .background(answer: answer)
        backgroundResults["background-\(taskID)"] = (followUps[index].text, answer)
        return true
    }

    /// Finished background runs settle into the transcript before the next turn, so they stay
    /// where they happened.
    private func settleBackgroundRuns() {
        for record in followUps {
            guard case .background(let answer?) = record.state, let taskID = record.taskID else { continue }
            appendLocal(.notice(Notice(id: "background-sent-\(taskID)", kind: "background-sent", text: record.text)))
            appendLocal(.notice(Notice(id: "background-\(taskID)", kind: "background", text: answer)))
        }
        followUps.removeAll { if case .background(_?) = $0.state { true } else { false } }
    }

    // Missed steers (`steerMissed`)

    /// Send as Message: a missed steer goes as a message of its own.
    func sendMissed(_ record: FollowUpRecord) {
        followUps.removeAll { $0.id == record.id }
        sendOrQueue(QueuedFollowUp(text: record.text))
    }

    func discardMissed(_ record: FollowUpRecord) {
        followUps.removeAll { $0.id == record.id }
    }

    /// Unread steers when the turn ends. Hermes sends one it never read as the next turn by
    /// itself, right away, as it does what it holds in its queue; if that turn doesn't come, or
    /// the turn was stopped (Stop drops unread steers), the steer is missed.
    /// - Parameter newest: the newest stored message before this turn.
    private func settleSteers(stopped: Bool, after newest: Int?, readLive: [SteerNote]) {
        armedSteers = []
        // The steers the stored reply has (the last few rows: a redirect splits it).
        let storedSteers = Set(items.suffix(8).flatMap { item -> [String] in
            if case .assistant(let turn) = item { turn.steers.map(\.text) } else { [] }
        })
        // A redirect whose answer was lost is stored as a message of its own if Hermes took it: a
        // message from the person stored since this turn's own, never an earlier one with the same words.
        let storedSince = Set(rawMessages.filter { message in
            message.role == "user" && !message.isWaitingInQueue && (message.id ?? 0) > (newest ?? Int.max)
        }.map(\.content.text).dropFirst())
        // Shown as read but not in what Hermes stored: it never got there. Never lose one quietly.
        for note in readLive where !storedSteers.contains(note.text) {
            followUps.append(FollowUpRecord(text: note.text, state: .steerWaiting, turnID: nil))
        }
        // Read after all, by the stored transcript: the reply shows it in place.
        followUps.removeAll { $0.isPending && (storedSteers.contains($0.text) || ($0.answerLost && storedSince.contains($0.text))) }
        for index in followUps.indices where followUps[index].isPending {
            if stopped || !turnUsesGateway {
                followUps[index].state = .steerMissed
            } else {
                followUps[index].state = .steerCarriedOver
                captionsByText[followUps[index].text] = .steerAfterReply
                expectedFromGateway.append(ExpectedGatewayTurn(text: followUps[index].text, kind: .steerAfterReply, voiceRedirectToken: nil))
            }
        }
        guard !expectedFromGateway.isEmpty else { return }
        carryOverTimeout?.cancel()
        carryOverTimeout = Task {
            try? await Task.sleep(for: .seconds(6))
            // A turn under way, or one held for its start, is the one carrying it (`takeExpectedFromGateway`).
            guard !Task.isCancelled, !isWorking, live == nil, !nextTurn.isHolding else { return }
            // Nothing came: the steer is missed, and what the gateway held has gone some other way.
            let timedOutTokens = gatewayHeld.entries.compactMap(\.voiceRedirectToken)
                + expectedFromGateway.compactMap(\.voiceRedirectToken)
            animateRows {
                for index in followUps.indices where followUps[index].state == .steerCarriedOver {
                    followUps[index].state = .steerMissed
                }
            }
            expectedFromGateway = []
            if !timedOutTokens.isEmpty { markHeldTokensWithdrawn(timedOutTokens) }
            animateRows { gatewayHeld.removeAll() }
            drainQueueIfIdle()
        }
    }

    /// A turn the gateway started by itself: the carried-over steers or held message it sends. Hermes
    /// sends one envelope of its queue per turn, the steers it couldn't deliver joined to the head
    /// (`GatewayHeldQueue`): this turn carries those and the head, and the rest stay held for the
    /// turns after it.
    @discardableResult
    private func takeExpectedFromGateway(promoteExpected: Bool = true, consumePendingAttach: Bool = true) -> [UUID] {
        let result: VoiceHeldTurnCoordinator.PromotedExpectedResult
        if consumePendingAttach, let pending = pendingAttachPromotion {
            pendingAttachPromotion = nil
            result = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
                pending,
                into: live?.turn.id,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
        } else {
            result = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: live?.turn.id,
                promoteExpected: promoteExpected,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
        }
        applyPromotedExpectedUI(result)
        return result.promotedTokens
    }

    private func applyPromotedExpectedUI(_ result: VoiceHeldTurnCoordinator.PromotedExpectedResult) {
        guard result.didConsumeExpected else { return }
        carryOverTimeout?.cancel()
        followUps.removeAll { $0.state == .steerCarriedOver }
        let texts = result.texts
        guard !texts.isEmpty else { return }
        let caption: FollowUpCaption = result.steers.isEmpty ? .fromQueue : .steerAfterReply
        let text = texts.joined(separator: "\n\n")
        let lastUser = items.last { if case .user = $0 { true } else { false } }
        if case .user(let entry)? = lastUser, texts.contains(entry.text) { return } // already stored (Hermes keeps it at once)
        let entry = UserEntry(id: "local-\(UUID().uuidString)", text: text, timestamp: .now)
        userCaptions[entry.id] = caption
        captionsByText[text] = caption
        pendingUser = entry
    }

    private func reconcileAttachedQueue(
        rawHead: String?,
        displayHead: String?,
        rawQueuedPrompts: [String]? = nil,
        displayPrompts: [String]? = nil,
        usesAuthorityPending: Bool = false
    ) {
        let result = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
            rawHead: rawHead,
            displayHead: displayHead,
            rawQueuedPrompts: rawQueuedPrompts,
            displayPrompts: displayPrompts,
            usesAuthorityPending: usesAuthorityPending,
            gatewayHeld: &gatewayHeld,
            expectedFromGateway: &expectedFromGateway
        )
        for captionText in result.addedCaptionTexts {
            captionsByText[captionText] = .fromQueue
        }
        if let dropped = result.dropped {
            giveBackDropped(dropped)
        }
    }

    // The queue (Send Next)

    /// Whenever the chat becomes idle and reachable (a turn's end, a load after a relaunch, an idle
    /// reconnect, a turn recovered as idle, a hold that cleared), the first queued message goes,
    /// one per turn, unless Stop paused the queue or something else holds the chat (`UpNext.next`).
    /// A held message waits for its Send; the ones behind it go as usual.
    /// - Parameter afterLoad: a load or a reconnect, not a turn's end here: only in a chat the
    ///   person has opened since launch.
    private func drainQueueIfIdle(afterLoad: Bool = false) {
        let chat = UpNext.Chat(turnHoldsChat: isWorking || isFinishing || isBotTurnOpen || nextTurn.isHolding,
                               reachable: isReachable, paused: queuePaused, waitsForChat: waitsForChat,
                               expectsGatewayTurn: !expectedFromGateway.isEmpty, sendsOnLoad: sendOnLoad != nil,
                               opened: openedSinceLaunch || !(afterLoad || keptFromRelaunch),
                               isStartingFresh: holdsForFreshStart)
        guard let first = UpNext.next(in: queue, chat: chat, isHeld: \.isHeld, isEditing: isBeingEdited) else { return }
        sendQueued(first)
    }

    /// The queued message is in the field: the queue skips it until the edit ends.
    func isBeingEdited(_ item: QueuedFollowUp) -> Bool {
        editingQueued?.original.id == item.id
    }

    /// What a queued row offers: nothing while it's edited, Remove only while Stop pauses Up Next
    /// (`UpNextRowActions`, `docs/follow-ups.md` §4b, §4c).
    func rowActions(for item: QueuedFollowUp) -> UpNextRowActions {
        UpNextRowActions.of(beingEdited: isBeingEdited(item), paused: queuePaused)
    }

    /// A queued message's number in the tray (`UpNext.number`); nil once it has left the queue.
    func queuedNumber(of id: QueuedFollowUp.ID) -> Int? {
        queue.firstIndex { $0.id == id }.map {
            UpNext.number(at: $0, gatewayHeld: gatewayQueued.count, removedAt: removedQueued?.index)
        }
    }

    /// The number a removed message had, for its place in the tray ("Message 2 removed").
    func removedNumber(_ removal: UpNextRemoval<QueuedFollowUp>) -> Int {
        UpNext.number(at: removal.index, gatewayHeld: gatewayQueued.count)
    }

    /// Sends a queued message now, as the next turn (`prompt.submit {queued: true}`: the gateway
    /// never makes it a steer).
    func sendQueued(_ item: QueuedFollowUp) {
        guard !isWorking, !isFinishing, !isBotTurnOpen, !isBeingEdited(item), !holdsForFreshStart else { return }
        captionsByText[item.text] = .fromQueue
        // The tray gives up the message as it appears in the chat, in one movement.
        animateRows {
            queue.removeAll { $0.id == item.id }
            start(id: item.id, text: item.text, images: item.images, files: item.files, skills: item.skills, parts: item.parts, voice: item.voice)
            lastPromotedQueuedID = item.id
            lastPromotedTurnID = live?.turn.id
            if let turnID = live?.turn.id {
                promotedQueuedTurns[item.id] = turnID
            }
            withdrawnQueuedIDs.remove(item.id)
            if let pendingUser { userCaptions[pendingUser.id] = .fromQueue }
        }
    }

    func moveQueued(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard !queuePaused, !source.contains(where: { queue.indices.contains($0) && isBeingEdited(queue[$0]) }) else { return }
        queue.move(fromOffsets: source, toOffset: destination)
    }

    /// VoiceOver's "Move up" / "Move down".
    func moveQueued(_ item: QueuedFollowUp, by offset: Int) {
        guard rowActions(for: item).reorder, let index = queue.firstIndex(where: { $0.id == item.id }) else { return }
        let target = index + offset
        guard queue.indices.contains(target) else { return }
        queue.swapAt(index, target)
    }

    func moveQueuedToTop(_ item: QueuedFollowUp) {
        guard rowActions(for: item).reorder, let index = queue.firstIndex(where: { $0.id == item.id }), index > 0 else { return }
        queue.insert(queue.remove(at: index), at: 0)
    }

    /// Remove on a queued row: it leaves at once, and its place offers Undo for a few seconds
    /// (`docs/follow-ups.md` §4b). A message that already started sending is gone from the queue,
    /// so there's nothing to remove or undo; the one being edited isn't offered Remove.
    func removeQueued(_ item: QueuedFollowUp) {
        guard rowActions(for: item).remove else { return }
        var left = queue
        guard let removal = UpNextRemoval.remove(item.id, from: &left) else { return }
        withdrawnQueuedIDs.insert(item.id)
        animateRows { queue = left }
        removedQueued = removal
        removedQueuedExpiry?.cancel()
        removedQueuedExpiry = Task { [weak self] in
            try? await Task.sleep(for: UpNext.undoWindow)
            guard !Task.isCancelled, let self, self.removedQueued == removal else { return }
            self.animateRows { self.endRemovedQueued() }
        }
    }

    /// Undo on a removed message's place, or ⌘Z: it goes back where it was, if the queue hasn't
    /// changed since.
    func undoRemoveQueued() {
        guard let removal = removedQueued else { return }
        var restored = queue
        guard removal.undo(in: &restored) else {
            endRemovedQueued()
            return
        }
        withdrawnQueuedIDs.remove(removal.item.id)
        endRemovedQueued()
        animateRows { queue = restored }
    }

    private func endRemovedQueued() {
        removedQueued = nil
        removedQueuedExpiry?.cancel()
        removedQueuedExpiry = nil
    }

    func clearQueue() {
        withdrawnQueuedIDs.formUnion(queue.map(\.id))
        if editingQueued != nil { cancelEditingQueued() }
        endRemovedQueued()
        queue = []
    }

    /// Resume on Up Next paused after Stop (§4c): the first message goes now, or, while the
    /// stopped turn still settles, as soon as it has.
    func resumeQueue() {
        guard queuePaused else { return }
        queuePaused = false
        resumeFirst(turnHoldsChat: isWorking || isFinishing || isBotTurnOpen || isStopping)
    }

    /// Resume's one rule (`UpNext.resume`), when it's tapped and again when the stopped turn it
    /// waited for ends: the first message goes as an empty-field Send would send it.
    private func resumeFirst(turnHoldsChat: Bool) {
        switch UpNext.resume(queue, turnHoldsChat: turnHoldsChat, reachable: isReachable, waitsForChat: waitsForChat,
                             isStartingFresh: holdsForFreshStart, isEditing: isBeingEdited) {
        case .send(let first): sendQueued(first)
        case .whenTurnEnds: resumesAfterStop = true
        case .lift: drainQueueIfIdle()
        }
    }

    /// Steer Now: a queued message goes into the running turn as a steer.
    func steerNow(_ item: QueuedFollowUp) {
        guard rowActions(for: item).sendNow, !holdsForFreshStart else { return }
        guard isWorking else {
            sendQueued(item)
            return
        }
        queue.removeAll { $0.id == item.id }
        if item.hasAttachments || !item.skills.isEmpty {
            holdForNextTurn(item)
        } else {
            steer(item.text)
        }
    }

    /// Edit on a queued row puts the message in the field; its row stays in its place, marked
    /// Editing, and Send saves it there (§4b). Editing another row first puts this one back
    /// unchanged. A message that already started sending is no longer in the queue to edit.
    func editQueued(_ item: QueuedFollowUp) {
        guard rowActions(for: item).edit else { return }
        if editingQueued != nil { cancelEditingQueued() }
        guard let current = queue.first(where: { $0.id == item.id }) else { return }
        stashedDraft = composerDraft.setAside
        editingQueued = EditingQueued(original: current)
        // Its quotes go back in the bar and its own words in the field; Send puts them together
        // again.
        let opened = openQuoted(current.text)
        let shift = current.text.utf16.count - opened.message.utf16.count
        composerDraft = ComposerDraft(
            text: opened.message,
            references: MessageParts.valid((current.parts?.references ?? []).map { var moved = $0; moved.location -= shift; return moved }, in: opened.message),
            quotes: opened.draft, images: current.images, files: current.files, skills: current.skills
        )
    }

    /// The strip's ✕, or Escape: the message stays as it was, and the draft from before comes back.
    func cancelEditingQueued() {
        guard editingQueued != nil else { return }
        editingQueued = nil
        composerDraft = ComposerDraft()
        restoreStashedDraft()
    }

    /// The draft set aside by `editQueued` comes back, beside any quotes the edited message left
    /// in the bar (`ComposerDraft.restored`).
    private func restoreStashedDraft() {
        guard let stashed = stashedDraft else { return }
        stashedDraft = nil
        composerDraft = stashed.restored(beside: replyingTo)
    }

    /// All the composer holds for the next message, read and replaced as one.
    private var composerDraft: ComposerDraft<ImageAttachment, FileAttachment> {
        get {
            ComposerDraft(text: draft, references: draftReferences, command: draftCommand, quotes: replyingTo,
                          images: attachments, files: files, skills: skills)
        }
        set {
            // The text first: setting it drops references that don't fit it.
            draft = newValue.text
            draftReferences = newValue.references
            draftCommand = newValue.command
            replyingTo = newValue.quotes
            attachments = newValue.images
            files = newValue.files
            skills = newValue.skills
        }
    }

    /// Sends the last user message again after a failed turn, images included.
    /// A chat opened from history has no message sent since launch: its last message from the
    /// person is sent again (as text; its pictures stay with the gateway's copy).
    func retryLastMessage() {
        guard !isWorking, !isFinishing, !isBotTurnOpen else { return }
        if !lastUserText.isEmpty || !lastUserImages.isEmpty || !lastUserFiles.isEmpty {
            // With its skills and mentions, as it was sent.
            sendOrQueue(QueuedFollowUp(text: lastUserText, parts: turnParts?.hasStructure == true ? turnParts : nil,
                                       skills: turnSkills, images: lastUserImages, files: lastUserFiles))
        } else if let text = lastSentText {
            sendOrQueue(QueuedFollowUp(text: text))
        }
    }

    /// The person's last message in the transcript.
    private var lastSentText: String? {
        for item in items.reversed() {
            if case .user(let entry) = item {
                let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : entry.text
            }
        }
        return nil
    }

    /// Add Key… on a turn whose provider refused Hermes's key: the new key goes to the gateway
    /// (`model.save_key`, Bot Mode), for this chat's Bot. The key is never kept or logged here.
    func saveProviderKey(_ key: String, for problem: ProviderProblem) async throws {
        guard let roster = gatewayRoster, roster.isConnected, let slug = problem.provider else {
            throw Problem.noBotModeKey(gateway: gatewayName, signIn: false, provider: problem.provider)
        }
        var params: [String: JSONValue] = ["slug": .string(slug), "api_key": .string(key)]
        if let profile = gatewayProfile { params["profile"] = .string(profile) }
        _ = try await roster.request("model.save_key", params, timeout: .seconds(30))
    }

    /// Sign In… on a turn whose provider's sign-in expired: Hermes's device-code sign-in in the
    /// browser (`POST /api/providers/oauth/<provider>/start`, then its poll), as the setup flow
    /// does for Nous. True once Hermes says it's approved.
    func signInToProvider(_ problem: ProviderProblem) async throws -> Bool {
        guard let roster = gatewayRoster, roster.isConnected, let provider = problem.provider else {
            throw Problem.noBotModeKey(gateway: gatewayName, signIn: true, provider: problem.provider)
        }
        let flow = try await roster.startProviderSignIn(provider: provider, profile: gatewayProfile)
        Task { @MainActor in _ = await BrowserSignIn.shared.open(flow.url) }
        defer { BrowserSignIn.shared.cancel() }
        for _ in 0..<120 {
            try await Task.sleep(for: .seconds(max(flow.interval, 1)))
            let status = try await roster.pollProviderSignIn(provider: provider, sessionID: flow.sessionID, profile: gatewayProfile)
            if status == "approved" { return true }
            if status != "pending" { return false }
        }
        return false
    }

    /// Whether Add Key… can reach the gateway: `model.save_key` runs over Bot Mode.
    var canSaveProviderKey: Bool { gatewayRoster?.isConnected == true }

    func dismissTurnError() {
        turnError = nil
        unconfirmed = nil
    }

    /// The transcript just loaded says how an uncertain turn really ended. A message Hermes didn't
    /// confirm keeps its card (and Send Again) until it shows up in the stored chat (`unconfirmed`).
    private func settleUncertainTurn() {
        if let unconfirmed {
            guard unconfirmed.wasStored(in: rawMessages) else { return }
            self.unconfirmed = nil
        }
        // Not while a turn that lost its run is held: the stored rows don't say how it ended yet.
        if turnError?.canRetry == false, heldOver?.endUnheard != true { turnError = nil }
    }

    /// `id` is the message's own: a queued one keeps its id, so Hermes knows it again if it already
    /// has it (`PromptSubmitContract`).
    private func start(id: UUID = UUID(), text: String, images: [ImageAttachment], files: [FileAttachment], skills: [String] = [], prompt: String? = nil, parts: MessageParts? = nil, voice: VoiceTurn? = nil) {
        // Whatever asked for a turn, none starts in a chat being archived: it goes in the new one.
        guard !holdsForFreshStart else {
            // A command's message goes as Hermes wrote it; a skill's goes with its skill.
            waitInUpNext(QueuedFollowUp(id: id, text: skills.isEmpty ? prompt ?? text : text, parts: parts, skills: skills, images: images, files: files, voice: voice))
            return
        }
        recoveryTask?.cancel() // a new turn: whatever an earlier one left uncertain shows with it
        lastPromotedQueuedID = nil
        lastPromotedTurnID = nil
        settleBackgroundRuns()
        hasUndoneMessage = false
        draftBeforeUndo = nil
        banner = nil
        refusedNotice = nil
        turnError = nil
        failureProblem = nil
        unconfirmed = nil
        lastUserText = text
        workspace?.widgets.noteEnteredTurn(text)
        lastUserImages = images
        lastUserFiles = files
        turnSkills = skills
        turnPrompt = prompt
        turnParts = parts
        turnVoice = voice
        failureIsRetryable = true
        // A voice message's recording is its bubble, not a file chip.
        let voice = files.first { VoiceMessageFile.isVoiceMessage($0.name) }
        var entry = UserEntry(id: "local-\(UUID().uuidString)", text: text, timestamp: .now,
                              fileNames: files.map(\.name).filter { !VoiceMessageFile.isVoiceMessage($0) }, skillNames: skills)
        entry.voicePath = voice?.name
        if let parts, parts.hasStructure, parts.command == nil { entry.parts = parts }
        userImages[entry.id] = images
        armedSteers = []
        queuePaused = false
        sendsAfterStop = false
        resumesAfterStop = false
        // A turn still being recovered is over, as far as Hermes stored it: one moving thing per place.
        if heldOver?.endUnheard == true {
            storedReplyWait?.cancel()
            settleHeldTurn()
        }
        // Do not wrap the send commit in a global `withAnimation(.smooth)` transaction: that
        // attaches a 0.36 s spring to every row in `TranscriptView`'s stack, dragging the whole
        // transcript through `AttributeGraph` and `WholePointHeight`/`RowEdges` layout on every
        // frame while the send glide is moving the message up. `TranscriptView.land()` owns the
        // send's one motion (its 0.42 s glide).
        latestBeforeSent = latestAssistantTurn?.id
        pendingUser = entry
        redirectedParts = []
        live = LiveTurn(id: "live-\(UUID().uuidString)", sessionID: sessionID)
        if let live { turnBaseline = (live.turn.id, newestBeforeTurn, Set(items.map(\.id))) }
        sentTurns += 1
        beginDelivery(QueuedFollowUp(id: id, text: text, parts: parts?.hasStructure == true ? parts : nil, skills: skills, images: images, files: files))
        turnGate = TurnSettleGate()
        isRemoteTurn = false
        turnUsesGateway = usesGateway
        lastTurnModelSelection = model ?? effectiveBaselineModel
        if let liveID = live?.turn.id {
            dropDeferredRedirects(voiceTurnControl.beginSubmit(turnID: liveID, requiresGatewayReceipt: turnUsesGateway))
        }
        if turnUsesGateway {
            isBotTurnOpen = true
            turnTask = Task { await runGatewayTurn(text: text, images: images, files: files, messageID: id) }
            return
        }
        turnTask = Task { await runTurn(text: text, images: images, files: files, entryID: entry.id) }
    }

    /// The API server has no upload: readable files go inline after the message.
    private static func inlined(_ text: String, files: [FileAttachment], gateway: String) throws -> String {
        guard !files.isEmpty else { return text }
        var parts = text.isEmpty ? [] : [text]
        for file in files {
            guard let contents = file.inlineText else {
                throw Problem.notText(file: file.name, gateway: gateway)
            }
            parts.append(AttachedFiles.inline(name: file.name, contents: contents))
        }
        return parts.joined(separator: "\n\n")
    }

    private func runTurn(text: String, images: [ImageAttachment], files: [FileAttachment], entryID: String) async {
        guard let workspace, let client = workspace.client else { return }
        backgroundActivity.begin("Hermes reply")
        defer { backgroundActivity.end() }

        let input: String
        do {
            input = try Self.inlined(text, files: files, gateway: gatewayName)
        } catch {
            restoreDraft(text: text, images: images, files: files, error: error)
            return
        }
        // A busy or away gateway makes the message wait, not fail: the session and the run are
        // asked for again until it answers, the run under one `Idempotency-Key`, so it starts once
        // (`SendFailure.overHTTP`). A picture goes over a stream Hermes doesn't dedupe: not again.
        let idempotencyKey = UUID().uuidString
        // The same body each time: Hermes dedupes on the key and the body together.
        let runModel = model
        let runEffort = reasoningEffort
        modelFollow.sent(runModel)
        var attempt = 0
        var remembered = false
        // A POST that may have reached Hermes (in flight, or its answer lost): Stop can't give the
        // message back then, as Hermes may run it under the key.
        var postInFlight = false
        var mayHaveRun = false
        // The run whose end was heard: forgotten once the turn has settled from the stored chat, so a
        // relaunch before that still asks it (`askUnheardRun`).
        var heardRun: String?
        defer { if let heardRun { forgetRun(heardRun) } }
        do {
            while true {
                do {
                    let sessionID = try await ensureSession(client: client, workspace: workspace)
                    if attempt == 0 { await prepareInAppBrowser(.apiServer(sessionID: sessionID)) }
                    if !remembered, !images.isEmpty, let key = stableKey {
                        workspace.imageStore.remember(images, conversation: key, text: text)
                        remembered = true
                    }
                    waitingChatLeft()
                    if images.isEmpty {
                        postInFlight = true
                        let runID = try await client.startRun(
                            sessionID: sessionID,
                            input: input,
                            model: runModel,
                            reasoningEffort: runEffort,
                            idempotencyKey: idempotencyKey
                        )
                        endDelivery()
                        apply(.runStarted(runID: runID))
                        // Kept until its end is heard: a relaunch meanwhile asks it how it stands.
                        keptTurn.runID = runID
                        watchQueuedRun(runID, client: client)
                        try await follow(runID: runID, client: client)
                        heardRun = runID
                    } else {
                        try await streamChat(sessionID: sessionID, text: input, images: images, client: client)
                    }
                    break
                } catch where live?.runID == nil && images.isEmpty && !Task.isCancelled && SendFailure.overHTTP(error) == .sendAgain {
                    if postInFlight, !Self.neverReached(error) { mayHaveRun = true }
                    postInFlight = false
                    attempt += 1
                    markWaiting()
                    try await Task.sleep(for: SendFailure.pause(before: attempt))
                }
            }
        } catch {
            if error is CancellationError || Task.isCancelled, live?.runID == nil, mayHaveRun || postInFlight {
                // Stopped while a send that may have reached Hermes was being asked for again: it may
                // run there under its key, so it isn't given back to send twice. The chat says how it went.
                failureIsRetryable = false
                fail(.stoppedEarly)
                endDelivery()
                await finishTurn { try await self.fetchLatest($0) }
                return
            }
            if live?.runID == nil, SendFailure.overHTTP(error) != .mayHaveArrived {
                // Nothing started on the server; give the message back to the composer.
                restoreDraft(text: text, images: images, files: files, error: error)
                return
            }
            if error is CancellationError {
                live?.markStopped()
            } else if live?.runID == nil {
                // Hermes had a send with this key already: the chat says how it went, never a retry.
                failureIsRetryable = false
                fail(.unconfirmed(cause: problem(error)))
            } else {
                fail(problem(error))
            }
        }
        endDelivery() // a stream that ended with no event never said
        await finishTurn { try await self.fetchLatest($0) }
    }

    /// A run Hermes queued behind another turn in the chat answers `started` and sends nothing until
    /// it runs: only its status says it waits (`RunStatus.isQueued`). Asked every 2 s until it runs.
    private func watchQueuedRun(_ runID: String, client: HermesClient) {
        queuedRunWatch?.cancel()
        queuedRunWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.live?.runID == runID, self.isWorking else { break }
                guard let status = try? await client.runStatus(runID: runID) else { break }
                if status.isQueued != self.runWaitsInQueue { self.runWaitsInQueue = status.isQueued }
                if !status.isQueued { break }
                try? await Task.sleep(for: .seconds(2))
            }
            if self?.runWaitsInQueue == true { self?.runWaitsInQueue = false }
        }
    }

    /// While the run's events are quiet, its status is read now and then (`RunStatusWatch`): a
    /// gateway that lists a question only there (`pending_controls`) still gets its card, and a card
    /// answered on another device or expired goes (`docs/quick-actions.md` §3).
    private func watchRunStatus(runID: String, client: HermesClient) {
        runStatusWatch?.cancel()
        runStatusWatch = Task { [weak self] in
            var read: Date?
            var pause: TimeInterval = 1
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(min(max(pause, 0.25), RunStatusWatch.longestSleep)))
                guard let self, !Task.isCancelled, let live = self.live, live.runID == runID, !live.isFinished else { return }
                let now = Date.now
                pause = RunStatusWatch.pause(now: now, heard: self.lastRunEventAt, read: read,
                                             askingStep: RunStatusWatch.asks(live.turn),
                                             cardUp: self.runQuestions.isAsking(in: runID))
                guard pause == 0 else { continue }
                read = now
                pause = RunStatusWatch.longestSleep
                guard let status = try? await client.runStatus(runID: runID), !Task.isCancelled, self.live?.runID == runID else { continue }
                self.applyRunQuestions(status, runID: runID, readAt: now)
                // The run ended while its stream said nothing (a connection gone quiet without
                // closing): the stream is let go, and `follow` ends the turn from this status
                // rather than waiting out the stream (`docs/chat.md` §4b).
                if status.isTerminal {
                    self.subscription?.cancel()
                    return
                }
            }
        }
    }

    /// The run's status, read from `readAt`: its questions' cards come and go (`RunQuestions`).
    private func applyRunQuestions(_ status: RunStatus, runID: String, readAt: Date) {
        for change in runQuestions.reconcile(status, runID: runID, readAt: readAt) {
            applyRunQuestion(change)
        }
    }

    private func applyRunQuestion(_ change: RunQuestions.Change) {
        switch change {
        case .show(let request):
            // A card up already comes again when Hermes's event brought its deadline forward.
            if let index = requests.firstIndex(where: { $0.id == request.id }) {
                requests[index].deadline = request.deadline
            } else {
                receive(request)
            }
        case .end(let id, let ending):
            withdrawRequest(id: id, method: "clarify", reason: ending == .timedOut ? "timeout" : "resolved")
        case .drop(let id):
            withdrawRequest(id: id, method: "clarify", reason: nil)
        }
    }

    /// A question a `/v1/runs` turn asks on its events (`clarify.request`), or stopped waiting on.
    private func runQuestionEvent(_ event: TurnEvent) {
        switch event {
        case .questionAsked(let prompt):
            guard let runID = live?.runID, let request = runQuestions.ask(prompt, runID: runID) else { return }
            applyRunQuestion(.show(request))
        case .questionSettled(let id):
            guard let ending = runQuestions.settle(id) else { return }
            applyRunQuestion(.end(id: id, ending))
        default:
            break
        }
    }

    /// A `/v1/runs` turn's approval card going up, or Hermes no longer waiting on one
    /// (`approval.settled`): the card goes, with a line unless it was answered here or the person
    /// is stopping the reply, which ends the prompt with it (the turn says how it ended).
    private func runApprovalEvent(_ event: TurnEvent) {
        switch event {
        case .approvalRequested(let approval) where approval.gatewayRequestID == nil:
            runApprovals.show(approval)
        case .approvalSettled(let id, let generation):
            guard let ending = runApprovals.settle(id, generation: generation), !isStopping,
                  let receipt = Self.withdrawalReceipt(ending == .timedOut ? "timeout" : "resolved") else { return }
            addReceipt(receipt.text, symbol: receipt.symbol)
        default:
            break
        }
    }

    /// A request that certainly never reached the gateway (refused at connect, a name that
    /// couldn't be looked up, no network).
    nonisolated static func neverReached(_ error: any Error) -> Bool {
        switch error {
        case HermesError.unreachable(_, .cannotConnect), HermesError.unreachable(_, .noRoute),
             HermesError.unreachable(_, .nameNotFound), HermesError.unreachable(_, .offline):
            true
        case let error as URLError:
            [.cannotConnectToHost, .cannotFindHost, .notConnectedToInternet, .dnsLookupFailed].contains(error.code)
        default:
            false
        }
    }

    private func ensureSession(client: HermesClient, workspace: BotWorkspace) async throws -> String {
        if let sessionID { return sessionID }
        // Under an id chosen here: asked for again, Hermes makes it once (`createSession(id:)`).
        let session = try await client.createSession(id: newSessionID)
        sessionID = session.id
        stableKey = session.stableID
        waitingChatCreated(session.stableID)
        apply(.sessionChanged(session.id))
        workspace.adopt(self, session: session)
        return session.id
    }

    /// Follows a detached run, re-attaching to its event stream whenever it drops.
    ///
    /// A lost connection never fails the turn: the run keeps executing on the gateway,
    /// so this keeps trying (and says "Reconnecting…") until it learns the outcome. Once Hermes has
    /// swept the run's events (`RunFollow`), its status alone is followed, and the live line says so.
    /// - Parameter listening: off for a run joined after a relaunch (`joinUnheardRun`): its events
    ///   would replay what its stored part holds, so its status alone is followed.
    private func follow(runID: String, client: HermesClient, listening: Bool = true) async throws {
        var failures = 0
        var eventsGone = !listening
        while true {
            try Task.checkCancellation()
            let seqBefore = live?.lastSeq
            if !eventsGone {
                lastRunEventAt = .now
                let subscription = Task { @MainActor [weak self] in
                    for try await event in client.runEvents(runID: runID, after: self?.live?.lastSeq) {
                        guard let self else { return }
                        if self.connectionNote != nil { self.connectionNote = nil }
                        self.lastRunEventAt = .now
                        self.apply(event.event, seq: event.seq)
                        if self.live?.isFinished == true { return }
                    }
                }
                self.subscription = subscription
                watchRunStatus(runID: runID, client: client)
                defer {
                    runStatusWatch?.cancel()
                    runStatusWatch = nil
                }
                do {
                    try await withTaskCancellationHandler {
                        try await subscription.value
                    } onCancel: {
                        subscription.cancel()
                    }
                } catch {
                    // Transport errors are handled below by asking for the run's status. A 404 says
                    // the events are gone for good, even if the run goes on.
                    if RunFollow.eventsGone(after: error) {
                        eventsGone = true
                        ConnectionLog.logger.notice("chat: Hermes no longer keeps this run's events; following its status")
                    }
                }
                self.subscription = nil
            }
            try Task.checkCancellation() // the whole turn was cancelled
            if live?.isFinished == true { return }
            if live?.lastSeq != seqBefore { failures = 0 }

            // The stream ended early. Reconcile with the run's status.
            let status: Result<RunStatus, any Error>
            let readAt = Date.now
            do {
                status = .success(try await client.runStatus(runID: runID))
            } catch {
                try Task.checkCancellation()
                status = .failure(error)
            }
            switch RunFollow.next(eventsGone: eventsGone, status: status) {
            case .end:
                if case .success(let ended) = status { applyTerminal(ended) }
                return
            case .recover:
                // Hermes keeps a run's status for an hour and not over a restart: nothing runs, and
                // the stored chat says how the turn ended (`TurnRecovery`, `docs/chat.md` §2).
                live?.settleUnheard()
                return
            case .waitForSignIn:
                // The access gateway wants the person to sign in again. The chat's banner says so
                // and offers the sign-in, so this asks nothing more until it's done
                // (`resumeIfNeeded` ends the wait); the run goes on on the gateway meanwhile
                // (`docs/connecting-and-voice.md` §11.10).
                if connectionNote != nil { connectionNote = nil }
                workspace?.checkConnectionNow()
                skipBackoff = false
                let pause = Task { try await Task.sleep(for: .seconds(3600)) }
                self.backoff = pause
                try? await withTaskCancellationHandler {
                    try await pause.value
                } onCancel: {
                    pause.cancel()
                }
                self.backoff = nil
                skipBackoff = false
                failures = 0
                continue
            case .listen, .watchStatus:
                if case .success(let running) = status {
                    if var approval = running.approval, live?.approval == nil, !runApprovals.isSettled(approval.id) {
                        // Its status lists it without the run: this is the run its answer goes to.
                        approval.runID = approval.runID ?? runID
                        apply(.approvalRequested(approval))
                    }
                    applyRunQuestions(running, runID: runID, readAt: readAt)
                    if running.isQueued != runWaitsInQueue { runWaitsInQueue = running.isQueued }
                }
            }
            if eventsGone {
                // Nothing more will stream: the run's status, read every few seconds, is the turn's
                // true state, and the stored reply takes over when it ends (`finishTurn`).
                // Waiting on the person, the card says so; queued, the header does (`runWaitsInQueue`).
                connectionNote = live?.approval == nil && !runQuestions.isAsking(in: runID) ? RunFollow.line : nil
                try await Task.sleep(for: .seconds(RunFollow.statusInterval))
                continue
            }

            // A deliberate re-attach (app came back to the foreground) isn't a failure.
            if skipBackoff {
                skipBackoff = false
                continue
            }
            failures += 1
            if failures >= 2 {
                connectionNote = String(localized: "Reconnecting…")
            }
            let delay = min(15, 0.5 * pow(2, Double(failures)))
            let backoff = Task { try await Task.sleep(for: .seconds(delay)) }
            self.backoff = backoff
            try? await withTaskCancellationHandler {
                try await backoff.value
            } onCancel: {
                backoff.cancel()
            }
            self.backoff = nil
        }
    }

    /// Streams a multimodal turn. On this transport a dropped connection ends the turn.
    private func streamChat(sessionID: String, text: String, images: [ImageAttachment], client: HermesClient) async throws {
        let stream = client.streamChat(
            sessionID: sessionID,
            text: text,
            imageDataURLs: images.map(\.dataURL),
            model: model,
            reasoningEffort: reasoningEffort
        )
        do {
            for try await event in stream {
                endDelivery()
                apply(event.event, seq: event.seq)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // The connection dropped; the run may still have finished. Ask before giving up.
            guard let runID = live?.runID, let status = try? await client.runStatus(runID: runID), status.isTerminal else {
                throw error
            }
            applyTerminal(status)
        }
        // A cancelled consumer ends the loop without throwing.
        if Task.isCancelled {
            live?.markStopped()
            return
        }
        if live?.isFinished == false, let runID = live?.runID, let status = try? await client.runStatus(runID: runID), status.isTerminal {
            applyTerminal(status)
        }
        if live?.isFinished == false {
            fail(.streamClosed(cause: nil))
        }
    }

    /// A turn kept as still working after it ended with nothing in it (`finishTurn`): the chat is
    /// read again every 5 s until the stored reply takes its place. After 3 minutes without one,
    /// it says so, with Reload, and keeps looking a while longer (`recoverSoon`).
    private func awaitStoredReply() {
        storedReplyWait?.cancel()
        storedReplyWait = Task { [weak self] in
            for _ in 0..<36 {
                try? await Task.sleep(for: .seconds(5))
                guard let self, !Task.isCancelled else { return }
                // Handed over, or a turn runs here again (it took the waiting turn's place).
                guard self.heldOver != nil, self.live == nil else { return }
                if !self.isFetching, !self.isFinishing { self.reload() }
            }
            guard let self, !Task.isCancelled, self.heldOver != nil, self.live == nil else { return }
            self.stopWaitingForReply()
        }
    }

    private func stopWaitingForReply() {
        guard let held = heldOver, var turn = held.reply, turn.isWorking else { return }
        let message = String(localized: "Hermes hasn't answered this here yet. Reload to see whether it has.")
        turn.state = .failed(message)
        turn.finishedAt = .now
        heldOver?.shown = Array(held.shown.dropLast()) + [.assistant(turn)]
        if let index = items.lastIndex(where: { $0.id == turn.id }) { items[index] = .assistant(turn) }
        failureIsRetryable = false
        turnError = TurnFailure(message: message, canRetry: false, problem: .heldNoReply, turnID: turn.id)
        recoverSoon()
    }

    /// A turn that never heard how it ended (`LiveTurn.settleUnheard`: Hermes reaped the session
    /// while the socket was down, a run's status is gone) and whose stored rows weren't whole at its
    /// end: the app finds out by itself (`TurnRecovery`, `docs/chat.md` §2). It keeps its last state
    /// meanwhile, with nothing new moving, and looks again after 1, 2, 4, 8 and 15 s: a turn running
    /// again carries on in its place, stored whole its rows take over, still partway it ended there
    /// ("Stopped"). Only when no look could read the chat, or Hermes says it's gone, does the turn say
    /// it lost track, and why, with Reload.
    private func recoverHeldTurn(after found: TurnRecovery.Look, since unheardAt: Date) {
        storedReplyWait?.cancel()
        storedReplyWait = Task { [weak self] in
            var recovery = TurnRecovery()
            var step = recovery.next(after: found, elapsed: Date.now.timeIntervalSince(unheardAt))
            while case .wait(let seconds) = step {
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled, self.heldOver?.endUnheard == true else { return }
                // Another turn started here: this one is over, as far as Hermes stored it.
                guard self.live == nil else {
                    self.settleHeldTurn()
                    return
                }
                let look = await self.lookAtHeldTurn(within: TurnRecovery.timeout(elapsed: Date.now.timeIntervalSince(unheardAt)))
                step = recovery.next(after: look, elapsed: Date.now.timeIntervalSince(unheardAt))
                LoadTrace.mark(self.stableKey ?? "?", "recovering a turn: look \(recovery.looks), \(step)")
            }
            guard let self, !Task.isCancelled, self.heldOver?.endUnheard == true, self.live == nil else { return }
            switch step {
            case .settle: self.settleHeldTurn()
            case .lost(let reason): self.loseHeldTurn(reason)
            case .follow, .handOver, .wait: break
            }
        }
    }

    /// One look at Hermes for a turn being recovered: the stored chat read and applied (whole, its
    /// rows take over in `rebuild`), and over the gateway the chat attached again when it isn't (a
    /// turn running carries on in its place, `reopenHeldTurn`).
    private func lookAtHeldTurn(within limit: TimeInterval) async -> TurnRecovery.Look {
        guard let sessionID else { return .gone }
        do {
            let page = try await fetchLatest(sessionID, within: limit)
            guard heldOver != nil, live == nil else { return live == nil ? .stored : .running }
            await applyLoaded(page)
        } catch {
            return TurnRecovery.look(after: error)
        }
        if heldOver == nil { return .stored }
        if usesGateway, runtimeSessionID == nil, gatewayRoster?.isConnected == true {
            _ = await attachGatewayChat()
        }
        if live != nil { return .running }
        return heldOver == nil ? .stored : .partway
    }

    /// The turn being recovered ended where Hermes stored it (`AssistantTurn.endedPartway`). It stays
    /// held as that: should the rest be stored after all, the stored rows still take over. A turn
    /// running on the chat later is another one.
    private func settleHeldTurn() {
        guard let held = heldOver, let reply = held.reply, reply.isWorking,
              let index = items.lastIndex(where: { $0.id == reply.id }),
              case .assistant(let placed) = items[index] else { return }
        let settled = placed.endedPartway(cutOff: held.cutOff, messages: rawMessages)
        heldOver?.shown = Array(held.shown.dropLast()) + [.assistant(settled)]
        heldOver?.endUnheard = false
        animateRows { items[index] = .assistant(settled) }
        keepStoppedMark(settled.state, rows: rawMessages)
        announceSettledTurn()
    }

    /// The turn being recovered: the app couldn't find out how it ended, and says why
    /// (`turnHeaderLost`); Reload asks again (`reloadLostTurn`).
    private func loseHeldTurn(_ reason: LostTurn) {
        guard let held = heldOver, let reply = held.reply,
              let index = items.lastIndex(where: { $0.id == reply.id }),
              case .assistant(let placed) = items[index] else { return }
        let lost = placed.lost(reason)
        heldOver?.shown = Array(held.shown.dropLast()) + [.assistant(lost)]
        animateRows { items[index] = .assistant(lost) }
        failureIsRetryable = false
        turnError = TurnFailure(message: reason.line, canRetry: false, problem: .lost(reason), turnID: lost.id)
        announceSettledTurn(lost: true)
    }

    /// The person's Reload on a turn the app lost track of, once the chat is read. Stored whole, it
    /// has handed over to its rows already (`rebuild`); still partway, the session said it's idle,
    /// so nothing more is coming and it ended there (`AssistantTurn.settledAfterLoss`). It stays
    /// held as that: should the rest be stored after all, the stored rows still take over. The
    /// chat's own reads never settle it, as a busy database's late reply is still on its way.
    private func settleLostTurn() {
        guard settlesLostTurn else { return }
        settlesLostTurn = false
        guard let held = heldOver, let reply = held.reply,
              let index = items.lastIndex(where: { $0.id == reply.id }),
              case .assistant(let placed) = items[index],
              let settled = placed.settledAfterLoss(cutOff: held.cutOff, messages: rawMessages) else { return }
        // As placed: with the steps Hermes stored when they went further than what it heard.
        heldOver?.shown = Array(held.shown.dropLast()) + [.assistant(settled)]
        animateRows { items[index] = .assistant(settled) }
        heldOver?.endUnheard = false
        if let failure = turnError, LostTurn(line: failure.message) != nil { turnError = nil }
        keepStoppedMark(settled.state, rows: rawMessages)
        announceSettledTurn()
    }

    /// A turn that ended without finishing, and whose stored rows stop partway, ended there: kept so
    /// on the device (`midTurnEndedAt`), so a relaunch shows it ended rather than drawing those rows
    /// as a turn still working (`TranscriptBuilder.stoppedMark`).
    private func keepStoppedMark(_ state: AssistantTurn.State, rows: [SessionMessage]) {
        guard let mark = TranscriptBuilder.stoppedMark(endedAs: state, messages: rows) else { return }
        midTurnEndedAt = mark
    }

    /// A turn held on screen that the turn now running here continues: one kept as still working
    /// (the same one, come back, or the next), and one that never heard how it ended (it lost its
    /// run, or couldn't re-attach): a turn running on the chat now is that one, carrying on in its
    /// place rather than below a copy of itself saying it was lost. Its error card goes with it.
    private func reopenHeldTurn() {
        storedReplyWait?.cancel()
        guard let held = heldOver, var turn = held.reply, turn.isWorking || held.endUnheard,
              let index = items.lastIndex(where: { $0.id == turn.id }) else { return }
        heldOver?.shown = Array(held.shown.dropLast())
        // One kept as still working because it waits for its reply goes: the turn running is the
        // next. One being recovered (`recoverHeldTurn`) is the turn running.
        guard !turn.isWorking || held.endUnheard, index == items.indices.last else {
            items.remove(at: index)
            return
        }
        // It carries on live (`LiveTurn.joining`).
        turn.state = .streaming
        turn.finishedAt = nil
        items[index] = .assistant(turn)
        if turnError?.canRetry == false { turnError = nil }
        recoveryTask?.cancel()
    }

    private func applyTerminal(_ status: RunStatus) {
        switch status.status {
        case "completed":
            apply(.completed(output: status.output, usage: status.usage, runtime: status.runtime))
        case "cancelled":
            apply(.cancelled)
        case "interrupted":
            apply(.interrupted(status.error))
        default:
            apply(.failed(status.error))
        }
    }

    private func apply(_ event: TurnEvent, seq: Int? = nil) {
        // The card is the step: the widget tool's own steps never show (`docs/widgets.md` §2).
        if widgetToolEvent(event) { return }
        runQuestionEvent(event)
        runApprovalEvent(event)
        trackSteers(event)
        applyToLive(SequencedTurnEvent(seq: seq, event: event))
    }

    /// Streamed words go into the turn at once, but the transcript hears of them at most 15 times
    /// a second: a reply streams in tens of pieces a second, and redrawing it for each one was a
    /// tenth of the Mac's main thread while it wrote (`docs/chat.md` §3). The new words fade in
    /// along the line either way. Anything else that changes the turn redraws it at once.
    private func applyToLive(_ event: SequencedTurnEvent) {
        // Streamed words and reasoning change only the turn's text: they go in at once and the
        // chat hears of them, mirrors included, once per frame or so (`docs/chat.md` §3). Anything
        // else goes through `live`, which redraws and brings every mirror up to date at once.
        guard liveStorage?.redrawsLater(for: event.event) == true else {
            live?.apply(event)
            return
        }
        liveStorage?.apply(event)
        liveVersion &+= 1
        guard wordsRedraw == nil else { return }
        wordsRedraw = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(66))
            guard let self, !Task.isCancelled else { return }
            wordsRedraw = nil
            syncDerivedState()
            withMutation(keyPath: \.live) {}
        }
    }

    private func finishTurn(fetch: @escaping (String) async throws -> SessionTranscript) async {
        let wasStopping = isStopping
        isStopping = false
        if connectionNote != nil { connectionNote = nil }
        settleFallback?.cancel()
        guard let finished = live else { return }
        // Skills shows a skill Hermes wrote here without a refresh (docs/bots-groups-skills.md §3).
        if !finished.turn.createdSkills.isEmpty { workspace?.skillsChanged() }
        // A question the turn asked goes with it; the turn says how it ended.
        for id in runQuestions.endAll() { applyRunQuestion(.drop(id: id)) }
        runApprovals.endAll()
        let finishing = UUID()
        finishingTurn = finishing
        isFinishing = true
        defer {
            if finishingTurn == finishing {
                finishingTurn = nil
                isFinishing = false
            }
            // The turn Hermes started as this one ended (a carried-over steer, its queue) shows now.
            releaseNextTurn()
        }
        if let newID = finished.sessionID, newID != sessionID {
            sessionID = newID
        }
        if case .failed(let message) = finished.turn.state {
            let retryHelps = finished.turn.providerFailure?.retryHelps ?? true
            turnError = TurnFailure(
                message: message, canRetry: failureIsRetryable,
                problem: failureProblem ?? .runFailed(message, canRetry: failureIsRetryable, retryHelps: retryHelps),
                turnID: finished.turn.id, provider: finished.turn.providerProblem)
        }
        failureProblem = nil
        let stoppedByUser = wasStopping || finished.turn.state == .stopped
        let waitsForReply = !stoppedByUser && finished.turn.endedEmpty
        heldOver = nil // a turn before this one that never got its stored rows: too late to match
        heldReceipts = [] // its answers go with it
        settlesLostTurn = false // a Reload asked for that turn, never for this one
        storedReplyWait?.cancel()
        // What was on screen, in order, to hand its identities to the stored rows.
        let shownRows = (pendingUser.map { [TranscriptItem.user($0)] } ?? []) + redirectedParts + [.assistant(finished.turn)]
        // Hermes can write the turn's rows a moment after it says the turn ended. A transcript
        // without them would swap your message for its stored copy as a new row (it left and came
        // back) and drop the reply: ask again for up to about 2 s, then keep what's on screen.
        let newestBefore = turnBaseline?.turnID == finished.turn.id ? turnBaseline?.newest : newestBeforeTurn
        let rowsBefore = turnBaseline?.turnID == finished.turn.id ? turnBaseline?.rows : nil
        turnBaseline = nil
        var transcript: SessionTranscript?
        // Folded off the main thread, the reply's Markdown parsed ahead: the swap below is then
        // only the swap, not a whole chat built in one frame as the reply ends.
        var prepared: (messages: [SessionMessage], items: [TranscriptItem])?
        // What these reads found, for a turn that never heard its end (`TurnRecovery`): once one read
        // the chat stopping partway, that's known, whatever the next ones say. Its reads end within
        // the recovery's minute, however slow the backend is.
        var found = TurnRecovery.Look.unreachable
        let unheardAt = Date.now
        // The newest rows these reads found, whole or not (`keepStoppedMark`).
        var newestRows: [SessionMessage]?
        if let sessionID {
            for wait in [0, 500, 1500] {
                if wait > 0 { try? await Task.sleep(for: .milliseconds(wait)) }
                guard live?.turn.id == finished.turn.id else { return }
                // Fetch in an unstructured task: a turn that ended by cancellation must still reconcile.
                let fetched: SessionTranscript
                do {
                    let limit = finished.endedUnheard ? TurnRecovery.timeout(elapsed: Date.now.timeIntervalSince(unheardAt)) : nil
                    fetched = try await Task(operation: {
                        if let limit { return try await self.fetchLatest(sessionID, within: limit) }
                        return try await fetch(sessionID)
                    }).value
                } catch {
                    if found != .partway { found = TurnRecovery.look(after: error) }
                    continue
                }
                found = .partway
                newestRows = fetched.messages
                // By the rows Hermes said it stored the turn in, when it said; else a reply after its message.
                guard finished.persisted?.isStored(in: fetched.messages)
                        ?? TranscriptBuilder.holdsTurn(fetched.messages, after: newestBefore, stopped: stoppedByUser) else { continue }
                transcript = fetched
                if live?.turn.id == finished.turn.id, let merged = merge(fetched) {
                    let generation = rowsGeneration
                    let items = await Self.prepare(merged, hasEarlier: hasEarlierMessages, hidesSilence: botName != nil)
                    await preloadImages(for: items)
                    // A page loaded above meanwhile: put this page after it rather than drop it.
                    if generation == rowsGeneration {
                        prepared = (merged, items)
                    } else if let remerged = merge(fetched) {
                        prepared = (remerged, await Self.prepare(remerged, hasEarlier: hasEarlierMessages, hidesSilence: botName != nil))
                    }
                }
                break
            }
        }
        guard let ending = live, ending.turn.id == finished.turn.id else { return }
        // The stored rows take over from the live ones in place (same identities), in one
        // animated step: the reply's actions fade in where it ends instead of shoving it up.
        animateRows {
            if transcript != nil {
                // What was on screen before the stored rows came: older rows, never this turn's.
                var existing: Set<String> = []
                if let prepared {
                    existing = Set(items.map(\.id))
                    rebuild(from: prepared.messages, built: prepared.items)
                    saveCache()
                }
                handOverIdentity(shown: shownRows, existing: existing, before: rowsBefore)
                needsReconcile = false
                // As it is now: what came after its end (Hermes's self-review) goes along.
                carryOverExtras(from: ending.turn)
                if finished.turn.state == .stopped {
                    markLastTurnStopped()
                }
            } else {
                // Couldn't reach the server, or it hasn't written the turn yet: keep what streamed
                // in, in its stored rows' place (`TurnPlacement`), and read the chat again until
                // they're whole (`awaitStoredReply`). A turn that ended with nothing in it stays a
                // turn still working, never an empty space under the message; one that never heard
                // how it ended stays as it last was while the app finds out (`LiveTurn.heldTurn`,
                // `recoverHeldTurn`).
                var held = shownRows
                if let last = held.indices.last, case .assistant(var turn) = held[last] {
                    turn = ending.heldTurn
                    if waitsForReply {
                        turn.state = .streaming
                        turn.finishedAt = nil
                    }
                    held[last] = .assistant(turn)
                }
                // Failed without knowing how it ended ("Couldn't reconnect…"): the same, for a turn running again.
                var uncertain = finished.endedUnheard
                if case .failed = finished.turn.state, !failureIsRetryable { uncertain = true }
                heldOver = HeldTurn(shown: held, after: newestBefore, before: rowsBefore, persisted: finished.persisted,
                                     endUnheard: uncertain, cutOff: finished.cutOff)
                heldReceipts = turnReceipts
                turnReceipts = []
                items = TurnPlacement.place(held, userRowID: finished.persisted?.userRowID, after: newestBefore, in: items, messages: rawMessages) + heldReceipts
                needsReconcile = true
            }
            pendingUser = nil
            redirectedParts = []
            live = nil
            settleSteers(stopped: stoppedByUser, after: newestBefore, readLive: transcript == nil ? [] : (shownRows.flatMap { row -> [SteerNote] in
                if case .assistant(let turn) = row { turn.steers } else { [] }
            }))
        }
        // Its end was heard (Hermes said it, or the person stopped it), not guessed.
        if !finished.endedUnheard, failureIsRetryable || finished.turn.state == .stopped {
            keepStoppedMark(finished.turn.state, rows: newestRows ?? rawMessages)
        }
        loadState = .loaded
        completedTurns += 1
        if transcript != nil { announceSettledTurn() }
        if workspace?.currentConversation === self { ChatSounds.play(.received) }
        LoadTrace.mark(stableKey ?? "?", "turn end: \(shownRows.filter { id in items.contains { displayID(for: $0) == id.id } }.count)/\(shownRows.count) rows kept their identity\(transcript == nil ? ", held for a later load" : "")")
        if transcript == nil, sessionID != nil {
            if finished.endedUnheard {
                recoverHeldTurn(after: found, since: unheardAt)
            } else {
                awaitStoredReply()
            }
        }
        if let botName {
            seenActivity = .now
            seenChat = nil // the next roster read describes this turn
            if isOtherBotChat { roster?.otherChatsMayHaveMoved(botName) } else { roster?.turnFinished(in: botName) }
        } else {
            workspace?.turnFinished(in: self)
        }
        let resumes = resumesAfterStop
        resumesAfterStop = false
        if !queue.isEmpty {
            // Stop leaves the queue for a Send, unless one was pressed since, or Resume.
            if stoppedByUser { queuePaused = !(sendsAfterStop || resumes) }
            Task { @MainActor in
                // After the gateway has settled the turn.
                try? await Task.sleep(for: .milliseconds(300))
                if resumes {
                    let holds = self.isWorking || self.isFinishing || self.isBotTurnOpen || self.nextTurn.isHolding
                    self.resumeFirst(turnHoldsChat: holds)
                } else {
                    self.drainQueueIfIdle()
                }
            }
        }
    }

    /// The stored transcript keeps no inline diffs, full outputs, plan updates, usage or
    /// warnings; carry them over from the live turn that just finished.
    /// The first reply after your last message (steers don't count): where a split turn starts.
    private func firstPartOfLastTurn() -> Int? {
        guard let sent = items.lastIndex(where: {
            if case .user(let entry) = $0 { !entry.isSteer && entry.isFromPerson } else { false }
        }) else { return nil }
        return items[(sent + 1)...].firstIndex { if case .assistant = $0 { true } else { false } }
    }

    /// - Parameter heldID: the turn was held on screen under this id (`heldOver`): its stored copy
    ///   is the row that took its identity, and what it gathered meanwhile (a review) goes along.
    private func carryOverExtras(from live: AssistantTurn, heldAs heldID: String? = nil) {
        let handedOver = heldID.flatMap { id in items.lastIndex { rowAliases[$0.id] == id } }
        guard let index = handedOver ?? items.lastIndex(where: { if case .assistant = $0 { true } else { false } }),
              case .assistant(let turn) = items[index]
        else { return }
        var overlay = turnOverlays[turn.id] ?? TurnOverlay()
        if let heldID, let gathered = turnOverlays.removeValue(forKey: heldID) {
            overlay.review = overlay.review ?? gathered.review
        }
        overlay.review = overlay.review ?? live.review
        if overlay.plan.isEmpty { overlay.plan = live.plan }
        overlay.usage = overlay.usage ?? live.usage
        overlay.models = overlay.models ?? live.models
        // A warning comes as the agent starts: it goes on the turn's first part when a steer split it.
        if let warning = live.warning, let first = firstPartOfLastTurn(), first != index,
           case .assistant(let opening) = items[first] {
            turnOverlays[opening.id, default: TurnOverlay()].warning = warning
        } else {
            overlay.warning = overlay.warning ?? live.warning
        }
        turnOverlays[turn.id] = overlay
        for step in live.steps {
            guard case .tool(let tool) = step, let id = tool.callID,
                  tool.diff != nil || tool.output != nil || tool.risk != nil else { continue }
            if toolOverlays[id] == nil { toolOverlayOrder.append(id) }
            let output = tool.output.map { $0.utf8.count > Self.maxOverlayOutput ? String($0.suffix(Self.maxOverlayOutput)) : $0 }
            toolOverlays[id] = ToolOverlay(diff: tool.diff, output: output, risk: tool.risk)
        }
        if toolOverlayOrder.count > Self.maxToolOverlays {
            for id in toolOverlayOrder.prefix(toolOverlayOrder.count - Self.maxToolOverlays) { toolOverlays[id] = nil }
            toolOverlayOrder.removeFirst(toolOverlayOrder.count - Self.maxToolOverlays)
        }
        applyOverlays()
    }

    /// Puts what only live turns knew back on the stored rows (`turnOverlays`, `toolOverlays`).
    private func applyOverlays() {
        // Changed rows go in at once: each write to `items` works out everything derived from it.
        if let updated = overlaid(items) { items = updated }
    }

    /// `rows` with what the stored transcript can't say carried over from live turns, or nil when
    /// nothing changed.
    private func overlaid(_ rows: [TranscriptItem]) -> [TranscriptItem]? {
        guard !turnOverlays.isEmpty || !toolOverlays.isEmpty else { return nil }
        var updated = rows
        var changed = false
        for index in updated.indices {
            guard case .assistant(var turn) = updated[index] else { continue }
            let original = turn
            if let overlay = turnOverlays[turn.id] {
                if turn.plan.isEmpty { turn.plan = overlay.plan }
                turn.usage = turn.usage ?? overlay.usage
                turn.models = turn.models ?? overlay.models
                turn.warning = turn.warning ?? overlay.warning
                turn.review = turn.review ?? overlay.review
                if overlay.stopped {
                    turn.state = .stopped
                    turn.steps = turn.steps.map { step in
                        guard case .tool(var tool) = step, tool.result == nil else { return step }
                        tool.status = .failed
                        return .tool(tool)
                    }
                }
            }
            let overlaid = !toolOverlays.isEmpty && turn.steps.contains { step in
                if case .tool(let tool) = step, let id = tool.callID { toolOverlays[id] != nil } else { false }
            }
            if overlaid {
                turn.steps = turn.steps.map { step in
                    guard case .tool(var tool) = step, let id = tool.callID, let overlay = toolOverlays[id] else { return step }
                    tool.diff = tool.diff ?? overlay.diff
                    tool.output = tool.output ?? overlay.output
                    tool.risk = tool.risk ?? overlay.risk
                    return .tool(tool)
                }
            }
            if turn != original {
                updated[index] = .assistant(turn)
                changed = true
            }
        }
        return changed ? updated : nil
    }

    /// The stored transcript can't say a turn was stopped; carry that over from the live turn,
    /// along with which tool call was cut off.
    private func markLastTurnStopped() {
        guard let index = items.lastIndex(where: { if case .assistant = $0 { true } else { false } }),
              case .assistant(let turn) = items[index],
              !items[index...].contains(where: { if case .user = $0 { true } else { false } })
        else { return }
        turnOverlays[turn.id, default: TurnOverlay()].stopped = true
        applyOverlays()
    }

    // MARK: Delivery (docs/chat.md §4)

    /// The message just shown sets off (`delivery`). A quick gateway takes it before anything
    /// shows; after half a second it says "Sending…" (a big upload to a healthy Mac stays there),
    /// and "Waiting for <Mac>…" once the gateway is away or busy, or 10 s have gone without it.
    private func beginDelivery(_ message: QueuedFollowUp) {
        deliveryWatch?.cancel()
        delivery = .sending
        outgoingIsKept = false
        outgoing = OutboxItem(message: message, sentAt: .now, knownNewestID: SessionTranscript.newestID(rawMessages))
        if sessionID == nil, !isBotChat, waitingChat == nil {
            waitingChat = WaitingChat(title: message.line, model: model, effort: reasoningEffort,
                                      projectID: placement?.projectID, requestedID: newSessionID)
        }
        deliveryWatch = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, self.delivery == .sending else { return }
            self.deliveryNote = .sending
            var waited = 0.5
            while !Task.isCancelled, self.delivery == .sending {
                if self.gatewayAwayOrBusy || waited >= 10 {
                    self.markWaiting()
                    return
                }
                try? await Task.sleep(for: .seconds(1))
                // A long recording takes the gateway a while to transcribe: that's not waiting.
                if !self.isTranscribingVoice { waited += 1 }
            }
        }
    }

    /// The gateway this message goes to can't take it now: its socket is away, or it's busy.
    private var gatewayAwayOrBusy: Bool {
        if turnUsesGateway, let roster = gatewayRoster {
            return !roster.isConnected || roster.isBusy || workspace?.isBusy == true
        }
        return workspace?.isBusy == true || workspace?.connection.isFailed == true
    }

    /// Hermes can't take it yet: the gateway is busy, or away. Kept on the device from now on, so
    /// quitting the app loses nothing (`settleOutbox` looks for it after a relaunch).
    private func markWaiting() {
        guard delivery != nil, delivery != .waiting else { return }
        delivery = .waiting
        deliveryNote = .waiting
        keepWaitingChat()
        saveOutbox()
        ConnectionLog.logger.notice("chat: a message waits for the gateway (away: \(self.gatewayRoster.map { !$0.isConnected } ?? false, privacy: .public), busy: \(self.gatewayAwayOrBusy, privacy: .public))")
    }

    /// Hermes has the message (`prompt.submit` answered, the run started, its turn's first event),
    /// or it went back to the person or the queue: either way it's no longer on its way.
    private func endDelivery() {
        guard delivery != nil || outgoing != nil else { return }
        deliveryWatch?.cancel()
        deliveryWatch = nil
        let wasKept = delivery == .waiting || outgoingIsKept
        if let outgoing {
            ConnectionLog.logger.notice("chat: a message's delivery ended after \(Int(Date.now.timeIntervalSince(outgoing.sentAt) * 1000))ms\(wasKept ? ", having waited" : "", privacy: .public)")
        }
        delivery = nil
        deliveryNote = nil
        outgoing = nil
        outgoingIsKept = false
        if wasKept { saveOutbox() }
        // Hermes has a new chat's first message, or it went back to the person: nothing of it is
        // kept on the device any more.
        if let waitingChat {
            self.waitingChat = nil
            FollowUpQueueStore.save([], key: waitingChat.key)
            workspace?.forgetWaiting(waitingChat)
        }
    }

    // MARK: A new chat's first message (`WaitingChat`)

    /// The id this new chat is asked for under over the API server.
    private var newSessionID: String {
        if let id = waitingChat?.requestedID ?? newChatID { return id }
        let id = WaitingChat.newSessionID()
        newChatID = id
        return id
    }

    /// The message waits: the chat is kept on the device and listed until Hermes has it.
    private func keepWaitingChat() {
        guard let waitingChat, delivery == .waiting else { return }
        workspace?.keepWaiting(waitingChat, in: self)
    }

    /// Hermes made the chat: what was kept under the device's key moves to the chat's own.
    private func waitingChatCreated(_ stored: String) {
        guard var chat = waitingChat else { return }
        let before = chat.outboxKey
        chat.created(stored)
        waitingChat = chat
        guard before != stored else { return }
        if !queue.isEmpty {
            FollowUpQueueStore.save([], key: before)
            FollowUpQueueStore.save(queue, key: stored)
        }
        if delivery == .waiting {
            FollowUpQueueStore.saveOutbox([], key: before)
            saveOutbox()
        }
        keepWaitingChat()
    }

    /// The message is going out to Hermes: from now on it may have it, so a relaunch never sends
    /// it again by itself.
    private func waitingChatLeft() {
        guard var chat = waitingChat, let sessionID else { return }
        chat.left(in: sessionID)
        waitingChat = chat
        keepWaitingChat()
    }

    /// A new chat that waited when the app last ran goes again (`WaitingChat.Resume.send`).
    func sendWaiting(_ message: QueuedFollowUp) {
        start(id: message.id, text: message.text, images: message.images, files: message.files, skills: message.skills, parts: message.parts)
    }

    /// A new chat whose message had gone out when the app last ran (`WaitingChat.Resume.lookFor`):
    /// listed under its record until Hermes lists it (`nil` then), the message looked for once it loads.
    func restoreWaiting(_ chat: WaitingChat?) {
        waitingChat = chat
        if chat != nil { keptFromRelaunch = true }
    }

    /// The person deleted the chat while it waited: nothing more of it goes, and nothing stays.
    func discardWaiting() {
        guard let chat = waitingChat else { return }
        waitingChat = nil
        cancelAll()
        for key in Set([chat.key, chat.outboxKey]) {
            FollowUpQueueStore.save([], key: key)
            FollowUpQueueStore.saveOutbox([], key: key)
        }
    }

    private func saveOutbox() {
        guard let queueKey else { return }
        let keepsOutgoing = delivery == .waiting || outgoingIsKept
        FollowUpQueueStore.saveOutbox(keptFromBefore + (keepsOutgoing ? outgoing.map { [$0] } ?? [] : []), key: queueKey)
    }

    /// After a relaunch, messages the last run kept and never saw taken are looked for in the
    /// stored chat (`SubmitCheck`). One that's there arrived; one that isn't goes to the top of Up
    /// Next, held (`QueuedFollowUp.isHeld`) for the person to send or delete. Never sent again by
    /// itself: Hermes may have it stored in another form (mentions, files, skills), or later.
    private func settleOutbox() {
        guard !keptFromBefore.isEmpty else { return }
        let kept = keptFromBefore
        keptFromBefore = []
        let missing = kept.filter { item in
            !SubmitCheck.arrived(item.message.text, sentAt: item.sentAt, knownNewestID: item.knownNewestID, in: rawMessages)
        }
        if !missing.isEmpty {
            animateRows {
                queue.insert(contentsOf: missing.map { item in
                    var held = item.message
                    held.isHeld = true
                    held.note = .mayHaveArrived
                    return held
                }, at: 0)
            }
            ConnectionLog.logger.notice("chat: \(missing.count) message(s) kept from before a relaunch weren't in the chat; held in Up Next")
        }
        saveOutbox()
    }

    /// Ends the running turn with its row: the turn keeps the row's words, and the row shows under
    /// it once the turn settles (`TurnFailure.problem`).
    private func fail(_ problem: Problem) {
        guard live?.isFinished == false else { return }
        failureProblem = problem
        live?.markFailed(problem.message)
    }

    private func restoreDraft(text: String, images: [ImageAttachment], files: [FileAttachment], error: any Error, place: Problem.Context.Place = .gateway) {
        dropDeferredRedirects(voiceTurnControl.clearLiveTurn())
        endDelivery()
        pendingUser = nil
        live = nil
        isStopping = false
        var heldID: UUID?
        if draft.isEmpty, attachments.isEmpty, self.files.isEmpty {
            // As it was sent: its skills and mentions too.
            draft = text
            draftReferences = MessageParts.valid(turnParts?.references ?? [], in: text)
            attachments = images
            self.files = files
            skills = turnSkills
        } else {
            // Something new is in the field (typed while it waited): the message goes to the top
            // of Up Next, held for a Send, rather than being lost.
            var item = sentItem(text: text, images: images, files: files)
            item.isHeld = true
            heldID = item.id
            animateRows { queue.insert(item, at: 0) }
        }
        // A stop pressed before the run started is not an error, and a refusal isn't a failure:
        // it shows in Hermes's words, with Try Again where it helps (`refusalRow`, `docs/chat.md` §4d).
        guard !(error is CancellationError) else { return }
        let shown = problem(error, place)
        if shown.tone == .refusal {
            refusedNotice = RefusedNotice(problem: shown, heldItemID: heldID)
        } else {
            banner = shown
        }
    }

    /// Try Again on a refusal: the message goes again, from the field or from Up Next.
    func retryRefused() {
        guard let notice = refusedNotice else { return }
        refusedNotice = nil
        guard let id = notice.heldItemID else {
            send()
            return
        }
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        if isWorking || isFinishing || isBotTurnOpen {
            // It goes after the turn that's running, like any other message in Up Next.
            queue[index].isHeld = false
        } else {
            sendQueued(queue[index])
        }
    }

    /// New Chat with This Message, on a chat Hermes no longer has (`refuse.chatGone`,
    /// `docs/chat.md` §4d): the message, held in Up Next or back in the field, moves with its
    /// photos and files to a new chat's field, to send from there.
    func moveDraftToNewChat() {
        guard let workspace else { return }
        var message = QueuedFollowUp(text: draft, images: attachments, files: files)
        if let id = refusedNotice?.heldItemID, let held = queue.first(where: { $0.id == id }) {
            message = held
            if isBeingEdited(held) { cancelEditingQueued() }
            queue.removeAll { $0.id == held.id }
        } else {
            draft = ""
            attachments = []
            files = []
        }
        refusedNotice = nil
        banner = nil
        workspace.startNewChat()
        let chat = workspace.draft!
        chat.draft = message.text
        chat.attachments = message.images
        chat.files = message.files
    }

    // MARK: - Control

    func stop() {
        stop(voiceOnlyRedirects: false)
    }

    private func stop(voiceOnlyRedirects: Bool) {
        guard let live, !live.isFinished, !isStopping else { return }
        cancelPendingRedirects(forTurnID: live.turn.id, delegationID: nil, voiceOnly: voiceOnlyRedirects)
        isStopping = true
        queuePaused = true
        sendsAfterStop = false
        resumesAfterStop = false
        // The prompt already left: it may be with Hermes, so the turn is stopped there; the bubble
        // no longer says it waits. (Before it left, Stop gives the message back: `restoreDraft`.)
        if turnGate.sent || live.runID != nil { endDelivery() }
        if turnUsesGateway || isBotChat {
            stopBotTurn(voiceScoped: voiceOnlyRedirects)
            return
        }
        guard let runID = live.runID, let client = workspace?.client else {
            turnTask?.cancel()
            return
        }
        Task {
            // A queued run has no live agent yet and answers 409; keep asking until it stops.
            for _ in 0..<12 {
                guard self.live?.runID == runID, self.isWorking else { return }
                do {
                    try await client.stopRun(runID: runID)
                    break
                } catch {
                    if let status = try? await client.runStatus(runID: runID), status.isTerminal { break }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            // The event stream delivers the cancellation. If it never does, stop waiting.
            try? await Task.sleep(for: .seconds(15))
            if self.live?.runID == runID, self.isWorking {
                self.turnTask?.cancel()
            }
        }
    }

    /// `inBatch` runs instead of the receipt when Allow All answered it: the batch counts it.
    /// `reported` hears what became of the answer, for a Needs You row that sent it
    /// (`docs/inbox.md` §5a).
    func respond(to approval: ApprovalRequest, with choice: ApprovalChoice, quietly: Bool = false,
                 inBatch: (@MainActor () -> Void)? = nil, reported: (@MainActor (AnswerOutcome) -> Void)? = nil) {
        // A card fill is answered once or not at all: Hermes remembers nothing for cards, and no
        // card offers more (`docs/web.md` §4).
        if approval.isPaymentFill, choice == .session || choice == .always {
            reported?(.failed)
            return
        }
        // Hermes stopped waiting on it (`approval.settled`): the answer would go nowhere.
        if approval.gatewayRequestID == nil, runApprovals.isSettled(approval.id) {
            addReceipt(String(localized: "Not sent · already answered on another device"), symbol: "info.circle")
            reported?(.answeredElsewhere)
            return
        }
        WelcomeProgress.shared.mark(.runCommand)
        // The receipt waits until Hermes has the answer (`docs/errors.md` §8.4 approve.apiFailed).
        var landed = inBatch
        if landed == nil, !quietly { landed = { [weak self] in self?.addApprovalReceipt(for: approval, choice: choice) } }
        // Try Again answers it alone, with its own receipt.
        let again: @MainActor () -> Void = { [weak self] in self?.respond(to: approval, with: choice, quietly: quietly) }
        // One behind the card, stepped to in the dock: answered by its id, and the card's stays.
        if let index = waitingApprovals.firstIndex(where: { $0.id == approval.id }), pendingApproval?.id != approval.id {
            guard let roster = gatewayRoster, let requestID = approval.gatewayRequestID else {
                // `docs/errors.md` §8.4 approve.noRoster: the card stays in the dock to be answered.
                showBanner(.answerNotSent(gateway: gatewayName))
                reported?(.failed)
                return
            }
            waitingApprovals.remove(at: index)
            sendAnswer(.object(["choice": .string(choice.rawValue), "all": .bool(false)]), to: requestID, about: approval.summary,
                       roster: roster, landed: landed, again: again, reported: reported)
            return
        }
        defer { showNextApproval() }
        if approval.gatewayRequestID != nil {
            respondInBotChat(to: approval, with: choice, landed: landed, again: again, reported: reported)
            return
        }
        // The run that asked, as its event named it: a session stream's approval can come to a turn
        // that never learned its run (`docs/chat.md` §2). Nothing goes without both, and the card
        // stays up to be answered (`docs/errors.md` §8.4 approve.noRoster, approve.noRun).
        guard let client = workspace?.client else {
            showBanner(.answerNotSent(gateway: gatewayName))
            reported?(.failed)
            return
        }
        guard let runID = approval.answeringRun(turnRunID: live?.runID) else {
            showBanner(.answerNoRun)
            reported?(.failed)
            return
        }
        runApprovals.answer(approval.id)
        apply(.approvalResolved(requestID: approval.requestID))
        sendRunAnswer(.approval(approval, choice: choice), runID: runID, client: client, about: approval.summary, landed: landed,
                      reported: reported) { [weak self] cause in
            guard let self else { return }
            // The card comes back with the cause and Try Again; a turn that ended has no card to answer.
            guard self.live?.isTurn(ofRun: runID) == true, self.isWorking, self.runApprovals.unanswer(approval.id) else {
                self.showBanner(Problem.answerFailed(cause).withoutButtons)
                return
            }
            self.apply(.approvalRequested(approval))
            self.showBanner(.answerFailed(cause), retry: again)
        }
    }

    /// Answers a `/v1/runs` turn's approval or question. A busy or unreachable gateway gets the
    /// answer when it can: asked again for up to four minutes (Hermes waits five for an approval).
    /// A repeat that lands after the first finds nothing waiting, which may be its own first
    /// answer, so only the first says so. `landed` runs once Hermes has the answer; `failed` gets
    /// why it didn't go (`docs/errors.md` §8.4 approve.apiFailed). `question` is the request a
    /// question's answer goes to: its item says it wasn't sent.
    private func sendRunAnswer(_ answer: RunPromptAnswer, runID: String, client: HermesClient, about summary: String,
                               question: String? = nil, landed: (@MainActor () -> Void)? = nil,
                               reported: (@MainActor (AnswerOutcome) -> Void)? = nil,
                               failed: @escaping @MainActor (Problem) -> Void) {
        Task {
            let began = Date.now
            for attempt in 0... {
                do {
                    let outcome = try await client.answer(answer, runID: runID)
                    if outcome != .notPending || attempt > 0 {
                        // A repeat that finds nothing waiting most likely found its own first answer.
                        landed?()
                        reported?(.landed)
                    } else {
                        if !(question.map { markNotSent($0, .stoppedWaiting) } ?? false) {
                            // Answered on another device, timed out, or the turn ended.
                            addReceipt(String(localized: "Hermes stopped waiting before your answer got there · \(summary)"), symbol: "clock")
                        }
                        reported?(.stoppedWaiting)
                    }
                    return
                } catch let error as HermesError where error.isTransient && Date.now.timeIntervalSince(began) < 240
                            && self.live?.isTurn(ofRun: runID) == true {
                    try? await Task.sleep(for: .seconds(min(30, 2 << min(attempt, 4))))
                } catch {
                    failed(problem(error))
                    reported?(.failed)
                    return
                }
            }
        }
    }

    /// Answers a question a `/v1/runs` turn asked (`RunQuestions`) with its card's result, over
    /// HTTP: the card goes, its receipt stays, and an answer that couldn't go brings it back.
    private func answerRunQuestion(_ request: HermesRequest, with result: JSONValue, receipt: String?, symbol: String,
                                   reported: (@MainActor (AnswerOutcome) -> Void)?) {
        guard let client = workspace?.client, let asked = runQuestions.answer(request.id) else {
            reported?(.failed)
            return
        }
        moveCards { requests.removeAll { $0.id == request.id } }
        if let receipt { addReceipt(receipt, symbol: symbol, question: SettledQuestion.local(request: request, result: result)) }
        let answer = RunPromptAnswer.clarify(request, result: result, generation: asked.generation)
        sendRunAnswer(answer, runID: asked.runID, client: client, about: Self.title(of: request), question: request.id,
                      reported: reported) { [weak self] cause in
            guard let self else { return }
            // Its item says it wasn't sent, and why (`docs/errors.md` §8.4 approve.settledQuestion).
            self.markNotSent(request.id, .failed(Problem.shortCause(of: cause)))
            guard self.live?.runID == asked.runID, self.isWorking, let card = self.runQuestions.unanswer(request.id) else {
                self.showBanner(Problem.answerFailed(cause).withoutButtons)
                return
            }
            self.receive(card)
            self.showBanner(.answerFailed(cause)) { [weak self] in
                self?.answer(card, with: result, receipt: receipt, symbol: symbol)
            }
        }
    }

    /// Called when the app returns to the foreground. The socket may have died while
    /// suspended, so re-attach to the run at once; or reload a turn that ended offline.
    func resumeIfNeeded() {
        // The roster reconnects chats that run over its socket.
        guard !isBotChat, !(turnUsesGateway && isWorking) else { return }
        if isWorking, live?.runID != nil {
            skipBackoff = true
            subscription?.cancel()
            backoff?.cancel()
        } else if needsReconcile, !isFinishing {
            reload()
        }
    }

    /// A background push said this chat changed (`sync`): its stored rows are read now and kept on
    /// the device, so it shows as it is when the person comes back. Only read: attaching it would
    /// bring the socket back in the background. Returns once read.
    func readForSync() async {
        guard !isWorking, !isFinishing, sessionID != nil || isBotChat else { return }
        if !isFetching { reload(attaching: false) }
        await loadTask?.value
    }

    /// Back from the background: what happened meanwhile is read now, over HTTP, while the socket
    /// is still coming back (a connect, the Bots and a re-attach take seconds on a busy Mac).
    func catchUpOnReturn() {
        // A turn working over the socket, this device's or one started elsewhere, looks at the
        // stored chat now: it may have ended while the phone slept, and a socket that went quiet
        // never says so (`QuietTurn`).
        if turnUsesGateway, isWorking { watchQuietTurn(lookNow: true) }
        guard loadState == .loaded, sessionID != nil || isBotChat, isQuiet, !isFetching else { return }
        if let lastFetchedAt, Date.now.timeIntervalSince(lastFetchedAt) < 3 { return }
        reload()
    }

    func cancelAll() {
        pendingAttachment.cancel()
        deliveryWatch?.cancel()
        turnTask?.cancel()
        loadTask?.cancel()
        storedReplyWait?.cancel()
        midTurnRecovery?.cancel()
        unheardRunCheck?.cancel()
        reattachTask?.cancel()
        recoveryTask?.cancel()
        storedStepsTask?.cancel()
        subscription?.cancel()
        backoff?.cancel()
        settleFallback?.cancel()
        stuckTurnWatch?.cancel()
        stuckTurnWatch = nil
        quietTurnWatch?.cancel()
        quietTurnWatch = nil
        processWatch?.cancel()
        processWatch = nil
        processGeneration += 1
        midTurnWatch?.cancel()
        notifiedCatchUp?.cancel()
        quietRetry?.cancel()
        chatWaitRetry?.cancel()
        queuedRunWatch?.cancel()
        runStatusWatch?.cancel()
        stopGiveBack?.cancel()
        droppedGiveBack?.cancel()
        pendingAttachPromotion = nil
        pendingAuthorityVerification = nil
        gatewayQueueUncertain = false
        removedQueuedExpiry?.cancel()
        steerNoWord.values.forEach { $0.cancel() }
        steerNoWord = [:]
        queuedCause.values.forEach { $0.cancel() }
        queuedCause = [:]
        processesPublish?.cancel()
        justFinishedReset?.cancel()
        outputFlush?.cancel()
        botTurnDone?.resume()
        botTurnDone = nil
        // The chat is going: its browser is given back and closed (`docs/web.md` §6.5), and its
        // Previews, Terminal watch and Bot Screen connection go too (`docs/inspector.md` §3.2).
        inspectorStore?.tearDown()
        // Nor does its turn excuse a slow Mac any longer (`docs/connecting-and-voice.md` §3).
        (workspace ?? roster?.workspace)?.ownTurnCutOff(self)
    }
}

// MARK: - Bot Chat

/// A Bot Chat runs over the backend's gateway socket instead of the API server: the
/// chat is resumed by its stored id, prompts go to `prompt.submit`, events stream in
/// through the roster, and `session.info {running: false}` says the turn has settled.
extension ConversationModel {
    static let kickoffText = "Hey, tell me about yourself!"

    /// Events that mean a turn is under way, even one this device didn't start.
    private static let turnEvents: Set<String> = [
        "message.start", "message.delta", "message.interim", "reasoning.delta", "reasoning.available",
        "tool.start", "subagent.start",
    ]

    /// The person's first hello to a brand-new Bot, so it introduces itself.
    func sendKickoff() {
        guard isEmpty, !isWorking, !isBotTurnOpen else { return }
        start(text: Self.kickoffText, images: [], files: [])
    }

    fileprivate func reloadBotChat(attaching: Bool = true) {
        guard let roster, let botName else { return }
        LoadTrace.begin(stableKey ?? "?", "bot reload (connected: \(roster.isConnected))")
        loadTask?.cancel()
        fetchToken = nil // A cancelled load brings nothing: the roster's call back mustn't wait for it
        fetchAgain = false
        let opening = items.isEmpty
        if opening { loadState = .loading }
        let connected = roster.isConnected
        let reconnects = reconnectGeneration
        if !connected {
            roster.retryNow() // Reload means now, not after the backoff; the roster calls back once online
            // The stored chat is read all the same: it's plain HTTP, which a busy Mac answers long
            // before it gives a socket. Attaching waits for the roster's call back.
            guard opening || sessionID != nil || roster.bot(named: botName)?.canonicalSession != nil else { return }
        }
        let token = UUID()
        fetchToken = token
        loadTask = Task {
            defer { if fetchToken == token { fetchToken = nil } }
            // The kept copy goes up while the gateway's is asked for (`reload`).
            let kept = opening ? await keptTranscript() : nil
            async let shown: Void = opening ? showKept(kept) : ()
            do {
                let stored: String?
                if isOtherBotChat {
                    // Another chat is its own stored id; a new one has nothing to load yet.
                    stored = sessionID
                } else if !roster.isConnected, roster.bot(named: botName)?.canonicalSession == nil {
                    // Opened before the roster came (a launch, from the device): the id the chat
                    // had, else the kept copy's. Without either, the roster calls back once online.
                    stored = sessionID ?? kept?.sessionID
                    guard stored != nil else {
                        await shown
                        // Once online already, its call back came while this load was out and left
                        // the chat to it (`botChatReconnected`): ask again, or nothing would.
                        if !Task.isCancelled, roster.isConnected || roster.bot(named: botName)?.canonicalSession != nil {
                            LoadTrace.mark(stableKey, "the roster came meanwhile")
                            reload()
                        }
                        return
                    }
                } else {
                    stored = try await roster.resolveBotChat(botName)
                }
                LoadTrace.mark(stableKey, "resolved \(stored ?? "nil")")
                if let stored {
                    if sessionID != stored {
                        sessionID = stored
                    }
                    let page = try await fetchLatest(stored, holding: kept?.messages)
                    await shown
                    let transcript = try await latest(page, overKept: kept, id: stored)
                    LoadTrace.mark(stableKey, "fetched \(transcript.messages.count) rows")
                    guard !Task.isCancelled else { return }
                    guard !isWorking, !isFinishing else {
                        await showHistoryUnderTurn(transcript)
                        return
                    }
                    await applyLoaded(transcript)
                    LoadTrace.mark(stableKey, "applied \(items.count) items")
                }
                await shown
                let bot = roster.bot(named: botName)
                seenActivity = bot?.activitySession?.lastActive
                seenChat = bot?.canonicalSession.map(BotChatMark.init)
                loadState = .loaded
                if stored != nil { settleOutbox() }
                quietRetries = 0
                needsReconcile = false
                settleLostTurn()
                settleUncertainTurn()
                if attaching, sessionID != nil, runtimeSessionID == nil, roster.isConnected {
                    _ = await attachGatewayChat()
                    LoadTrace.mark(stableKey, "attached")
                }
                // As for a chat (`reload`): idle once loaded, Up Next goes.
                if attaching, !checksQueueAfterLoad, !Task.isCancelled { drainQueueIfIdle(afterLoad: true) }
                if fetchAgain, !Task.isCancelled { reload() }
            } catch is CancellationError {
            } catch {
                // Offline: what the device kept stays up, and the roster reloads once it's back.
                await shown
                guard !Task.isCancelled, connected || roster.isConnected else { return }
                if retriesQuietly(after: error) { return }
                // The roster came back or moved while this load was out, and left the chat to it:
                // it's asked again before anything reads as failed.
                let cameBack = !connected || reconnectGeneration != reconnects
                if fetchAgain || (cameBack && items.isEmpty) {
                    reload()
                    return
                }
                if items.isEmpty {
                    loadState = .failed(.loadFailed(problem(error, .backend)))
                } else {
                    banner = problem(error, .backend)
                }
            }
        }
    }

    /// Attaches this chat for a send. Hermes refuses a resume for a moment after a socket dropped
    /// mid-turn (4009 while that turn settles, 4007 once it's gone): a few quick tries over about
    /// 6 s while connected, then the send fails and its draft comes back.
    private func attachForSend() async throws -> String {
        for attempt in 0..<4 {
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt))) }
            let began = Date.now
            if await attachGatewayChat(patient: true) != nil, let runtimeSessionID { return runtimeSessionID }
            // A slow refusal is a busy gateway, not a settling turn: trying again would only wait longer.
            guard gatewayRoster?.isConnected == true, Date.now.timeIntervalSince(began) < 5 else { break }
        }
        // Without a socket the send waits for one and goes again (`runGatewayTurn`); one that's
        // there and keeps refusing gives the message back.
        guard gatewayRoster?.isConnected == true else { throw GatewaySocket.Failure.notConnected }
        throw Problem.attach(gateway: gatewayName, cause: nil)
    }

    /// `session.resume`: registers this chat on the socket so its events reach us.
    /// Returns whether a turn is running on the backend, or `nil` if it failed.
    @discardableResult
    /// - Parameter patient: for a send, waits as long as an open socket does for a frozen backend
    ///   (`BotRoster.patientTimeout`): the person's message goes when Hermes wakes, not into an error.
    fileprivate func attachGatewayChat(patient: Bool = false) async -> Bool? {
        if pendingAttachment.isPending { return await pendingAttachment.waitIfPending() }
        guard !isEvicted, let roster = gatewayRoster, let stored = sessionID else { return nil }
        let isOther = isOtherBotChat
        let key = stableKey
        let profile = gatewayProfile
        let isBotChat = isBotChat
        return await pendingAttachment.attach(
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return !self.isEvicted
            },
            resume: { [weak self] in
                if isOther, let key {
                    await roster.waitForEvictionRelease(for: key)
                    guard let self, !self.isEvicted, !Task.isCancelled else { return nil }
                }
                var params: [String: JSONValue] = ["session_id": .string(stored), "omit_messages": .bool(true)]
                if let profile { params["profile"] = .string(profile) }
                let timeout: Duration = patient ? BotRoster.patientTimeout : .seconds(45)
                // One return (`Result.awaiting`), avoiding the Swift -O miscompile (`swiftlang/swift#92698`).
                let resume = await Result.awaiting {
                    try await roster.request(timeout: timeout) { authority in
                        var params = params
                        // As the app's own platform (`desktop`, or `gui` under Hermes 1.0's authority), so
                        // Hermes can open and use the Inspector. The stored row keeps its own source; Bot
                        // chats keep theirs.
                        if !isBotChat { params["source"] = .string(SessionWire.chatSource(sessionAuthority: authority)) }
                        return SessionCall(method: "session.resume", params: params)
                    }
                }
                if case .success(let snapshot) = resume { return snapshot }
                if let self, !self.gatewayHeld.isEmpty { self.gatewayQueueUncertain = true }
                return nil
            },
            apply: { [weak self] snapshot in
                guard let self else { return nil }
                return self.applyResumeSnapshot(snapshot, isBotChat: isBotChat, roster: roster)
            },
            onSettled: { [weak self] in
                guard let self else { return }
                if isOther {
                    roster.recheckChatCacheCapacity()
                } else if !isBotChat {
                    self.workspace?.recheckChatCacheCapacity()
                }
            }
        )
    }

    private func applyResumeSnapshot(
        _ snapshot: ConversationCacheEviction.ResumeSnapshot, isBotChat: Bool, roster: BotRoster
    ) -> Bool {
        let raw = snapshot.raw
        let runtime = snapshot.runtimeSessionID
        // What `session.detach` names when this chat lets go of its session (Hermes 1.0).
        attachedSubscriptionID = snapshot.subscriptionID
        if runtime != runtimeSessionID {
            replayCursor = ReplayCursor()
            // The session runs on the model and effort Hermes reports: set again only if the chat's differs.
            let reportedM = Self.reportedModel(raw["info"])
            let reportedE = Self.reportedEffort(raw["info"])
            if reportedM != nil || reportedE != nil {
                appliedRunSettings = RunSettings(model: reportedM, effort: reportedE)
            } else {
                appliedRunSettings = nil
            }
        }
        runtimeSessionID = runtime
        if !isBotChat { roster.attach(self) }
        // A model picked for this chat on another device is the one its next message uses.
        sessionReported(raw["info"])
        // Attached on this socket now: the app's browser registers on it too (`docs/web.md` §6.2).
        inspectorIfLoaded?.browserIfLoaded?.chatReattached(runtime: runtime)
        if let info = LiveWorkspace(info: raw["info"]) { liveWorkspace = info }
        // Helpers that ran on while nobody watched (`subagent.list`).
        if !isBotChat { Task { await self.helpers.reconcile() } }
        let running = snapshot.isRunning
        // Only the time Hermes reports: without one, a lost send counts as taken (`LostPrompt`).
        attachedTurnStartedAt = running ? HermesDate.fromEpoch(raw["turn_started_at"]?.doubleValue) : nil
        let inflight = running ? InflightTurn(snapshot: raw) : nil
        let runningPrompt = running ? GatewayQueue.runningPrompt(in: raw) : nil
        let rawQueuedPrompts = GatewayQueue.queuedPrompts(in: raw)
        let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: raw)
        let rawQueuedHead = rawQueuedPrompts.first
        let displayPrompts = rawQueuedPrompts.map { $0.isEmpty ? String(localized: "Photo") : $0 }
        let displayHead = displayPrompts.first
        let resumedGeneration = raw["execution_generation"]?.truncatedIntValue
        attachedInflightUser = runningPrompt
        attachedQueuedHead = rawQueuedHead
        attachedQueuedPrompts = rawQueuedPrompts
        attachedUsesAuthorityPending = usesAuthorityPending
        attachedExecutionGeneration = resumedGeneration
        // Reconcile the reported queue against `runningPrompt` (`inflight` or authority
        // `pending`) before deciding whether a held voice ask actually promoted onto this
        // running turn (`VoiceHeldTurnCoordinator`).
        switch VoiceHeldTurnCoordinator.planAttach(
            running: running,
            hasLive: live != nil,
            inflightUser: runningPrompt,
            rawQueuedHead: rawQueuedHead,
            rawQueuedPrompts: rawQueuedPrompts,
            gatewayHeld: gatewayHeld
        ) {
        case .promoteAndBeginRemoteThenReconcile:
            if let skipped = VoiceHeldTurnCoordinator.dropSkippedBeforePromotion(
                inflightUser: runningPrompt,
                rawQueuedHead: rawQueuedHead,
                rawQueuedPrompts: rawQueuedPrompts,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            ) {
                giveBackDropped(skipped)
            }
            let startedAt = LiveTurn.joinedStart(reported: inflight?.startedAt ?? attachedTurnStartedAt, items: items)
            beginRemoteTurn(
                startedAt: startedAt,
                continuingStored: inflight?.isStored(in: items) ?? true,
                promoteExpected: true,
                executionGeneration: resumedGeneration
            )
            reconcileAttachedQueue(
                rawHead: rawQueuedHead,
                displayHead: displayHead,
                rawQueuedPrompts: rawQueuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending
            )
            gatewayQueueUncertain = false
        case .reconcileThenBeginRemoteWithoutPromotion:
            reconcileAttachedQueue(
                rawHead: rawQueuedHead,
                displayHead: displayHead,
                rawQueuedPrompts: rawQueuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending
            )
            gatewayQueueUncertain = false
            let startedAt = LiveTurn.joinedStart(reported: inflight?.startedAt ?? attachedTurnStartedAt, items: items)
            beginRemoteTurn(
                startedAt: startedAt,
                continuingStored: inflight?.isStored(in: items) ?? true,
                promoteExpected: false,
                executionGeneration: resumedGeneration
            )
        case .preserveProvenHeadOnLiveAttach:
            if let stale = pendingAttachPromotion {
                pendingAttachPromotion = nil
                giveBackDropped(stale.toDropped())
            }
            if let skipped = VoiceHeldTurnCoordinator.dropSkippedBeforePromotion(
                inflightUser: runningPrompt,
                rawQueuedHead: rawQueuedHead,
                rawQueuedPrompts: rawQueuedPrompts,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            ) {
                giveBackDropped(skipped)
            }
            pendingAttachPromotion = VoiceHeldTurnCoordinator.reserveProvenHeadForLiveAttach(
                executionGeneration: resumedGeneration,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            reconcileAttachedQueue(
                rawHead: rawQueuedHead,
                displayHead: displayHead,
                rawQueuedPrompts: rawQueuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending
            )
            gatewayQueueUncertain = false
        case .reconcileOnly:
            if !running {
                if let stale = pendingAttachPromotion {
                    pendingAttachPromotion = nil
                    giveBackDropped(stale.toDropped())
                }
                if live == nil {
                    recoverStoredMidTurn()
                }
            }
            reconcileAttachedQueue(
                rawHead: rawQueuedHead,
                displayHead: displayHead,
                rawQueuedPrompts: rawQueuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending
            )
            gatewayQueueUncertain = VoiceHeldTurnCoordinator.keepsQueueUncertainAfterAttach(
                plan: .reconcileOnly,
                running: running,
                hasLive: live != nil,
                hasHeld: !gatewayHeld.isEmpty
            )
        }
        if let inflight { adopt(inflight) }
        if running {
            executionFence.resumed(resumedGeneration, turn: live?.turn.id)
            if catchUpBuffer == nil, pendingAttachPromotion != nil {
                applyPendingAttachPromotionIfLive()
            }
        }
        if let connection = snapshot.pendingConnection {
            receive(connection)
        }
        // Cards answered on another device, or past their deadline, while this one was away.
        if let open = snapshot.openRequestIDs { takeDownEndedRequests(open: open) }
        // Hermes Agent 0.23 lists its session prompts apart (`prompts`), never in `open_requests`.
        if let rawPrompts = snapshot.rawPrompts {
            let listed = sessionPrompts.list(rawPrompts)
            for id in listed.ended { takeDownSessionPrompt(id, ending: .answeredElsewhere) }
            for card in listed.cards { raise(card) }
        }
        if let rawOpenIDs = snapshot.rawOpenRequestIDs {
            settleAnswers(open: rawOpenIDs, roster: roster)
            for request in snapshot.openRequests {
                // Answered here already (it goes again above): no card to answer twice.
                guard !answers.holds(request.id) else { continue }
                switch request {
                case .approval(_, let approval): receive(approval)
                case .request(_, let other): receive(other)
                }
            }
        }
        // The stored chat started processes: how they are now (an old chat's say "Ended").
        if needsProcessList { Task { await self.refreshProcesses() } }
        return running
    }

    /// The chat's runtime id, resuming the Bot Chat or creating it on first use.
    /// A session in this chat's profile, for commands the gateway scopes by session (`/memory`).
    func runtimeForCommands() async throws -> String {
        try await ensureRuntime()
    }

    /// What the memory tool saved or updated in this chat ("New in this chat" in Memory).
    var memorySaves: [String] {
        rows.flatMap { item -> [String] in
            guard case .assistant(let turn) = item else { return [] }
            return turn.memoryChanges.filter { $0.kind == .saved || $0.kind == .updated }.map(\.text)
        }
    }

    private func ensureRuntime() async throws -> String {
        if let runtimeSessionID { return runtimeSessionID }
        guard let botName else { return try await ensureChatRuntime() }
        guard let roster else { throw GatewaySocket.Failure.notConnected }
        if isOtherBotChat { return try await ensureOtherChatRuntime(botName, roster: roster) }
        if sessionID == nil {
            // Fails closed: a lookup error must never mint a second Bot Chat.
            sessionID = try await roster.resolveBotChat(botName)
        }
        if sessionID != nil {
            return try await attachForSend()
        }
        let created = try await roster.request("session.create", [
            "profile": .string(botName), "title": .string(botChatTitle),
            "hidden": .bool(true), "follow_profile_config": .bool(true),
        ])
        guard let runtime = created["session_id"]?.stringValue else {
            throw Problem.undecodable(method: "session.create")
        }
        runtimeSessionID = runtime
        replayCursor = ReplayCursor()
        sessionID = created["stored_session_id"]?.stringValue
        do {
            _ = try await roster.request("session.title", ["session_id": .string(runtime), "title": .string(botChatTitle)])
        } catch let error as GatewayRPCError where error.code == -32601 {
            // The session authority (Hermes Agent 0.23.3 and newer) has no `session.title`: it
            // named the chat from `session.create`'s `title`.
        }
        return runtime
    }

    /// Another chat of the Bot's: resumed, or for a new chat made now, on its first send, in the
    /// Bot's profile and untitled, so Hermes titles it from the conversation (`docs/bots-groups-skills.md` §1.2b).
    private func ensureOtherChatRuntime(_ botName: String, roster: BotRoster) async throws -> String {
        if sessionID != nil { return try await attachForSend() }
        // The same key on every try, under the name each dispatcher reads, so a create whose
        // answer was lost gets this chat back instead of a second one in the Bot's list.
        let requestKey = newChatCreateKey
        let created = try await roster.request { sessionAuthority in
            SessionCall(method: "session.create", params: [
                "profile": .string(botName), "follow_profile_config": .bool(true),
                sessionAuthority ? "request_id" : "idempotency_key": .string(requestKey),
            ])
        }
        guard let runtime = created["session_id"]?.stringValue else {
            throw Problem.undecodable(method: "session.create")
        }
        runtimeSessionID = runtime
        replayCursor = ReplayCursor()
        if let stored = created["stored_session_id"]?.stringValue {
            sessionID = stored
            roster.otherChatCreated(botName, chat: self, id: stored)
        }
        return runtime
    }

    /// The new chat got its stored id: it's kept under that from now on.
    func rekeyOtherChat(_ key: String) {
        guard isOtherBotChat, stableKey != key else { return }
        stableKey = key
    }

    /// `messageID` is the message's submission id, the same on every try (`PromptSubmitContract`).
    fileprivate func runGatewayTurn(text: String, images: [ImageAttachment], files: [FileAttachment], messageID: UUID) async {
        guard let roster = gatewayRoster else { return }
        backgroundActivity.begin("Hermes reply")
        defer { backgroundActivity.end() }
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // A voice message the device heard no words in: the gateway's are asked for now, beside
        // the upload, and the prompt goes once they're back (`docs/voice.md` §2).
        var text = text
        let voice = text.isEmpty ? files.first { VoiceMessageFile.isVoiceMessage($0.name) } : nil
        let transcription = voice.map { voice in Task { await self.gatewayWords(for: voice, roster: roster) } }
        defer { transcription?.cancel() }
        var submitted: SentPrompt?
        var tries = 0
        var submittedPrompt = text
        // Photos staged for this message and not taken back yet (`StagedImages`).
        var staged = StagedImages()
        var stagedOn: String?
        // Until Hermes has the message, a busy or away gateway makes it wait, not fail: with no
        // socket it waits for the Bots (for as long as it takes; Stop gives it back) and goes again.
        // Nothing can run twice: it goes again only when the prompt never left (`SendFailure`).
        sending: while true {
            submitted = nil
            turnGate = TurnSettleGate()
            do {
                if !roster.isConnected {
                    markWaiting()
                    // A new socket when it's back: the chat attaches to it afresh.
                    runtimeSessionID = nil
                }
                guard await roster.untilConnected() else { throw CancellationError() }
                var runtime = try await ensureRuntime()
                guard try await roster.allowsPromptPhotos(images.count) else {
                    isBotTurnOpen = false
                    restoreDraft(text: text, images: images, files: files, error: PromptSubmitContract.photoLimitRefusal)
                    return
                }
                if isBotChat, ["/new", "/reset", "/compact", "/compress"].contains(command) {
                    endDelivery()
                    try await compactBotChat(runtime: runtime, wasReset: command == "/new" || command == "/reset")
                    isBotTurnOpen = false
                    return
                }
                await applyRunSettings(runtime: runtime, roster: roster)
                if !staged.isEmpty {
                    // A try before this one staged them and never sent its prompt: not twice.
                    await takeBack(staged, runtime: runtime, roster: roster)
                    staged = StagedImages()
                }
                var references: [String] = []
                var resumed = false
                uploading: while true {
                    do {
                        stagedOn = runtime
                        for (index, image) in images.enumerated() {
                            staged.staged(try await roster.request("image.attach_bytes", mediaParams(runtime: runtime, [
                                "content_base64": .string(image.jpegData.base64EncodedString()),
                                "filename": .string("image-\(index + 1).jpg"),
                            ])))
                        }
                        references = []
                        for file in files {
                            references.append(try await attach(file, runtime: runtime, roster: roster, staged: &staged))
                        }
                        break uploading
                    } catch where PromptSubmitContract.isStaleSession(error) && !resumed {
                        // The backend no longer has this runtime id (another client closed the session,
                        // or a restart), or the session authority refuses the upload because this socket
                        // hasn't resumed the chat (`permission_denied`, as for the submit): what was
                        // staged went with it. Resume and upload again, once.
                        resumed = true
                        staged = StagedImages()
                        runtimeSessionID = nil
                        runtime = try await ensureRuntime()
                    }
                }
                if !images.isEmpty, let key = stableKey {
                    workspace?.imageStore.remember(images, conversation: key, text: text)
                }
                if let transcription, text.isEmpty {
                    // Hermes reads the words, not the recording: the prompt waits for them.
                    text = await withTaskCancellationHandler { await transcription.value } onCancel: { transcription.cancel() }
                    try Task.checkCancellation()
                    heardVoiceWords(text)
                }
                var prompt = botName.map { BotMentions.prompt(for: text, roster: roster.profiles, activeBot: $0) } ?? text
                if !references.isEmpty {
                    prompt = ([prompt] + references).filter { !$0.isEmpty }.joined(separator: "\n")
                }
                if let override = turnPrompt {
                    // A command's model-facing message (`command.dispatch` → send / skill).
                    prompt = override
                    rememberParts(prompt: prompt, text: text, skills: turnSkills)
                } else if let first = turnSkills.first {
                    // Skills go as `/skill` prefixes; the gateway expands them into the message.
                    var params: [String: JSONValue] = [
                        "name": .string(first),
                        "arg": .string((turnSkills.dropFirst().map { "/\($0)" } + [prompt]).joined(separator: " ")),
                        "session_id": .string(runtime),
                    ]
                    if let gatewayProfile { params["profile"] = .string(gatewayProfile) }
                    let expanded = try await roster.request("command.dispatch", params)
                    if let message = expanded["message"]?.stringValue, !message.isEmpty {
                        prompt = message
                    }
                    rememberParts(prompt: prompt, text: text, skills: turnSkills)
                } else if turnParts?.references.isEmpty == false {
                    rememberParts(prompt: prompt, text: text, skills: [])
                }
                await markForWidgets(runtime: runtime, roster: roster)
                await announceClient(runtime: runtime, text: prompt, roster: roster)
                await prepareInAppBrowser(.socket(sessionID: runtime))
                submittedPrompt = prompt
                turnGate.send()
                submitted = SentPrompt(at: .now, knownNewestID: SessionTranscript.newestID(rawMessages), prompt: prompt)
                waitingChatLeft()
                // A new message never becomes a steer or a redirect of a turn this device hasn't
                // seen yet (a process's notice, a held message Hermes sends as a turn ends, another
                // device's): with `queued` a busy chat queues it, and the answer says so.
                let submit = PromptSubmitContract(sessionID: runtime, text: prompt, queued: true,
                                                  extras: turnVoice?.submitParams ?? [:], submissionID: messageID.uuidString,
                                                  profile: gatewayProfile, images: staged)
                // Patient: on an open socket the answer comes when a frozen backend wakes; a socket that
                // dies fails it at once. One that goes quiet never answers, so the stored chat is read
                // meanwhile (`submitWatched`), counted from here.
                heardAt = .now
                heldAtSend = SessionTranscript.newestID(rawMessages)
                watchQuietTurn()
                // The backend forgot this runtime id (a restart): resume and send it again, once.
                let answer = try await PromptSubmitContract.submittingOnce(submit) { submit in
                    try await submitWatched(submit, roster: roster)
                } resume: {
                    runtimeSessionID = nil
                    runtime = try await ensureRuntime()
                    return runtime
                }
                endDelivery()
                chatWaitAttempts = 0
                chatHold = nil
                chatHolder = nil
                guard let answer else {
                    // The answer never came, and the stored chat holds the message and its reply:
                    // the turn ended while the socket said nothing, and its stored rows take over.
                    turnGate.take()
                    if live?.isFinished == false { apply(.completed(output: nil, usage: nil, runtime: nil)) }
                    await finishBotTurn()
                    return
                }
                // Only Hermes's answer says whether the message started its own turn (`SubmitAnswer`).
                // The session authority's receipt says only that it took it: sent here with no turn
                // seen, the turn that comes is this message's.
                let outcome = SubmitAnswer(result: answer)
                guard outcome.ownsTheNextTurn else {
                    hermesTook(outcome, item: QueuedFollowUp(
                        id: messageID, text: text, parts: turnParts?.hasStructure == true ? turnParts : nil, skills: turnSkills, images: images, files: files, voice: turnVoice
                    ))
                    return
                }
                if turnVoice != nil {
                    // Spoken turns are marked in the chat (`docs/voice.md` §4.3), by the row Hermes stored.
                    SpokenMessages.shared.markSent(localID: pendingUser?.id, rowID: outcome.userRowID, session: sessionID)
                }
                turnGate.take()
                if live?.runID == nil { apply(.runStarted(runID: runtime)) }
                if let liveID = live?.turn.id {
                    if outcome.startedItsTurn {
                        applyConfirmedVoiceTurn(id: liveID)
                    } else if turnVoice?.aside != nil {
                        let item = QueuedFollowUp(
                            id: messageID,
                            text: text,
                            parts: turnParts?.hasStructure == true ? turnParts : nil,
                            skills: turnSkills,
                            images: images,
                            files: files,
                            voice: turnVoice
                        )
                        let resumeTarget = answer["ref"]?["session_id"]?.stringValue ?? sessionID ?? runtime
                        switch await correlateAuthorityAdmission(
                            liveID: liveID,
                            submittedPrompt: prompt,
                            item: item,
                            resumeSessionID: resumeTarget
                        ) {
                        case .confirmed, .awaitingStart, .failedClosed:
                            break
                        case .repurposedBehindRemote:
                            await waitForBotTurn()
                            isRemoteTurn = false
                            await finishBotTurn()
                            return
                        case .clearedIdleProvisional:
                            return
                        }
                    } else {
                        applyConfirmedVoiceTurn(id: liveID)
                    }
                }
                break sending
            } catch {
                // Photos staged for a prompt Hermes didn't take would ride on the next message.
                if !staged.isEmpty, StagedImages.takeBack(after: error, promptSent: submitted != nil) {
                    if let stagedOn, roster.isConnected {
                        await takeBack(staged, runtime: stagedOn, roster: roster)
                        staged = StagedImages()
                    }
                } else {
                    staged = StagedImages() // the prompt may have them
                }
                // Nothing reached Hermes (no socket, or one gone before the prompt left): a Bot's chat
                // waits for its Bots and sends again; a normal chat goes over the API server below.
                let failure = SendFailure.overSocket(error)
                if isBotChat, !Task.isCancelled, live?.runID == nil, (submitted == nil && failure != .refused) || failure == .notSent {
                    runtimeSessionID = nil
                    tries += 1
                    // "Reconnect to continue": this socket's backend is retiring.
                    if (error as? GatewayRPCError)?.code == 5035 { await roster.reconnectNow() }
                    // With a socket there, a pause before the next try: never a spin.
                    if roster.isConnected { try? await Task.sleep(for: SendFailure.pause(before: tries)) }
                    continue sending
                }
                // The message went out and the answer never came (the socket closed, or the answer was
                // too late): it may be with Hermes already. Sending it again, by hand or over the API
                // server, ran it twice (three "ok"s on 2026-10-15), so what became of it is asked first.
                if let submitted, Self.mayHaveArrived(error) {
                    let arrival = await arrival(of: submitted)
                    ConnectionLog.logger.notice("chat: a send's answer was lost (\(BotRoster.describe(error), privacy: .public)); it \(String(describing: arrival), privacy: .public)")
                    endDelivery()
                    switch arrival {
                    case .running:
                        // Attached again: `LostPrompt.wasTaken` uses a 15 s window (or missing
                        // start time) for delivery recovery, which can match another device's
                        // recent turn while our voice ask is queued. Classify against
                        // `attachedInflightUser` and `attachedQueuedHead` (`VoiceHeldTurnCoordinator`):
                        // confirm only on positive running-turn ownership, correlate onto a held
                        // token (preserving Cancel/Steer across promotion and hang-up) when
                        // `attachedQueuedHead` positively matches, or fail closed otherwise.
                        turnGate.take()
                        if live?.runID == nil, let runtime = runtimeSessionID { apply(.runStarted(runID: runtime)) }
                        var repurposedBehindRemote = false
                        if let liveID = live?.turn.id {
                            let item = QueuedFollowUp(
                                id: messageID,
                                text: text,
                                parts: turnParts?.hasStructure == true ? turnParts : nil,
                                skills: turnSkills,
                                images: images,
                                files: files,
                                voice: turnVoice
                            )
                            switch VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                                liveID: liveID,
                                liveIsFinished: live?.isFinished ?? true,
                                turnGeneration: executionFence.generation(for: liveID),
                                snapshotGeneration: attachedExecutionGeneration,
                                submittedPrompt: submittedPrompt,
                                itemLine: item.line,
                                itemText: item.text,
                                item: item,
                                isTextOnly: !item.hasAttachments && item.skills.isEmpty,
                                after: turnBaseline?.newest ?? newestBeforeTurn,
                                isDelegatedVoice: turnVoice?.aside != nil,
                                inflightUser: attachedInflightUser,
                                queuedHead: attachedQueuedHead,
                                queuedPrompts: attachedQueuedPrompts,
                                displayPrompts: attachedQueuedPrompts.map { $0.isEmpty ? String(localized: "Photo") : $0 },
                                usesAuthorityPending: attachedUsesAuthorityPending,
                                gatewayHeld: &gatewayHeld,
                                expectedFromGateway: &expectedFromGateway,
                                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                                voiceTurnControl: &voiceTurnControl
                            ) {
                            case .confirmOwnedRunning(let actions):
                                executeConfirmedVoiceActions(actions, turnID: liveID)
                            case .repurposedQueuedBehindOther(_, _, let droppedRedirects, let addedCaptions, let keepQueueUncertain):
                                dropDeferredRedirects(droppedRedirects)
                                cancelOwnedRedirects(forTurnID: liveID, delegationID: nil)
                                for captionText in addedCaptions { captionsByText[captionText] = .fromQueue }
                                animateRows { pendingUser = nil }
                                isRemoteTurn = true
                                repurposedBehindRemote = true
                                gatewayQueueUncertain = keepQueueUncertain
                                Task { await readRemoteTurn() }
                            case .repurposedPendingPromotion(_, _, let pendingPromotion, let droppedRedirects, let addedCaptions, let dropped):
                                dropDeferredRedirects(droppedRedirects)
                                cancelOwnedRedirects(forTurnID: liveID, delegationID: nil)
                                for captionText in addedCaptions { captionsByText[captionText] = .fromQueue }
                                if let dropped { giveBackDropped(dropped) }
                                if let stale = pendingAttachPromotion {
                                    pendingAttachPromotion = nil
                                    giveBackDropped(stale.toDropped())
                                }
                                pendingAttachPromotion = pendingPromotion
                                gatewayQueueUncertain = false
                                animateRows { pendingUser = nil }
                                isRemoteTurn = true
                                repurposedBehindRemote = true
                                // `applyCatchUp` already ran inside `arrival(of:)`: on full replay
                                // `turnHasEnded == true` and `finishBotTurn()` -> `releaseNextTurn()`
                                // will consume `pendingAttachPromotion` on the successor's generation;
                                // on truncated replay (`!turnHasEnded`), the surviving `live` turn
                                // still holds the predecessor's stale generation, so promote it
                                // immediately via `executionFence.promoted(snapshotGeneration, ...)`.
                                if !turnHasEnded {
                                    applyPendingAttachPromotionIfLive()
                                }
                            case .failedClosed(_, let droppedRedirects):
                                dropDeferredRedirects(droppedRedirects)
                            }
                        }
                        await waitForBotTurn()
                        if repurposedBehindRemote { isRemoteTurn = false }
                        await finishBotTurn()
                        return
                    case .answered:
                        // Done already: the stored chat has it, and its reply.
                        if live?.isFinished == false { apply(.completed(output: nil, usage: nil, runtime: nil)) }
                        await finishBotTurn()
                        return
                    case .unfollowed:
                        // Its turn may still be running where this chat can't follow it: the card offers
                        // a reload, not a retry, and the chat reloads by itself until it's attached again.
                        failureIsRetryable = false
                        fail(.reattach(cause: nil))
                        await finishBotTurn()
                        recoverSoon()
                        return
                    case .unknown:
                        // Hermes may still take it, so it isn't sent again by itself: the card says so
                        // and offers Send Again, and goes once the message shows up (`unconfirmed`).
                        failureIsRetryable = false
                        fail(.unconfirmed(cause: nil, mayResend: true))
                        await finishBotTurn()
                        unconfirmed = LostPrompt(knownNewestID: submitted.knownNewestID, sentAt: submitted.at)
                        turnError?.mayResend = true
                        recoverSoon()
                        return
                    }
                }
                if let refusal = (error as? GatewayRPCError).flatMap(SendRefusal.init), refusal.action == .checkTheChat, let submitted {
                    // The gateway didn't confirm it in time and may have it queued (SESSION_OWNER_UNCONFIRMED):
                    // like a lost answer, never sent again by itself and never around it over the API
                    // server. The card says so, offers Reload, and Send Again only as the person's choice.
                    ConnectionLog.logger.notice("chat: the gateway didn't confirm a message; it isn't sent again by itself")
                    endDelivery()
                    isBotTurnOpen = false
                    failureIsRetryable = false
                    fail(Problem.refusal(refusal).offeringSendAgain)
                    await finishBotTurn()
                    unconfirmed = LostPrompt(knownNewestID: submitted.knownNewestID, sentAt: submitted.at)
                    turnError?.mayResend = true
                    recoverSoon()
                    return
                }
                if let refusal = (error as? GatewayRPCError).flatMap(SendRefusal.init), live?.runID == nil,
                   !(live?.turn.steps.isEmpty == false) {
                    // Hermes said why (`docs/chat.md` §4d). Never around it: the API server would be
                    // a second writer, or a second copy of a message the gateway may hold.
                    isBotTurnOpen = false
                    refused(refusal, text: text, images: images, files: files)
                    return
                }
                if !isBotChat, submitted == nil, !(error is GatewayRPCError || error is FileRefusal) || failure == .notSent {
                    // The socket couldn't take it and the prompt never left; the API server still can,
                    // if nothing started. Never around an answer Hermes gave: that would be a second
                    // writer, or a second copy of a message it may hold.
                    if live?.runID == nil, workspace?.client != nil, !(error is CancellationError) {
                        isBotTurnOpen = false
                        turnUsesGateway = false
                        runtimeSessionID = nil
                        if let liveID = live?.turn.id { applyConfirmedVoiceTurn(id: liveID) }
                        await runTurn(text: text, images: images, files: files, entryID: pendingUser?.id ?? "")
                        return
                    }
                }
                if live?.runID == nil, !(live?.turn.steps.isEmpty == false) {
                    isBotTurnOpen = false
                    restoreDraft(text: text, images: images, files: files, error: error, place: .backend)
                    return
                }
                fail(problem(error, .backend))
                endDelivery()
                break sending
            }
        }
        await waitForBotTurn()
        await finishBotTurn()
    }

    private enum AuthorityCorrelationOutcome {
        case confirmed
        case awaitingStart
        case repurposedBehindRemote
        case clearedIdleProvisional
        case failedClosed
    }

    /// Correlates a session-authority `.admitted` delegated voice submit (`status: "queued"` for
    /// both idle and busy chats) against `session.resume` before releasing deferred voice Cancel
    /// or Steer onto `liveID`.
    @discardableResult
    private func correlateAuthorityAdmission(
        liveID: String,
        submittedPrompt: String,
        item: QueuedFollowUp,
        resumeSessionID: String
    ) async -> AuthorityCorrelationOutcome {
        guard let roster = gatewayRoster, live?.turn.id == liveID else {
            return .failedClosed
        }
        let profile = gatewayProfile
        for attempt in 0..<2 {
            var params: [String: JSONValue] = [
                "session_id": .string(resumeSessionID),
                "omit_messages": .bool(true),
            ]
            if let profile { params["profile"] = .string(profile) }
            let snapshot = await quietly("session.resume", {
                try await roster.request(timeout: .seconds(20)) { authority in
                    var callParams = params
                    if !self.isBotChat { callParams["source"] = .string(SessionWire.chatSource(sessionAuthority: authority)) }
                    return SessionCall(method: "session.resume", params: callParams)
                }
            })
            guard live?.turn.id == liveID else { return .failedClosed }
            let displayPrompts = snapshot.map {
                GatewayQueue.queuedPrompts(in: $0).map { $0.isEmpty ? String(localized: "Photo") : $0 }
            }
            let action = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                liveID: liveID,
                liveIsFinished: live?.isFinished ?? true,
                turnGeneration: executionFence.generation(for: liveID),
                submittedPrompt: submittedPrompt,
                itemLine: item.line,
                itemText: item.text,
                item: item,
                isTextOnly: !item.hasAttachments && item.skills.isEmpty,
                after: turnBaseline?.newest ?? newestBeforeTurn,
                snapshot: snapshot,
                displayPrompts: displayPrompts,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &voiceTurnControl
            )
            switch action {
            case .confirmOwnedRunning(let actions, let snapshotGeneration):
                pendingAuthorityVerification = nil
                if let snapshotGeneration {
                    executionFence.resumed(snapshotGeneration, turn: liveID)
                }
                executeConfirmedVoiceActions(actions, turnID: liveID)
                return .confirmed

            case .repurposedQueuedBehindOther(let running, _, _, let droppedRedirects, let addedCaptions, let dropped, let keepQueueUncertain):
                pendingAuthorityVerification = nil
                dropDeferredRedirects(droppedRedirects)
                cancelOwnedRedirects(forTurnID: liveID, delegationID: nil)
                for captionText in addedCaptions { captionsByText[captionText] = .fromQueue }
                if let dropped { giveBackDropped(dropped) }
                gatewayQueueUncertain = keepQueueUncertain
                if running {
                    animateRows { pendingUser = nil }
                    isRemoteTurn = true
                    if !keepQueueUncertain, let snapshot, let inflight = InflightTurn(snapshot: snapshot) { adopt(inflight) }
                    return .repurposedBehindRemote
                }
                isBotTurnOpen = false
                isRemoteTurn = false
                turnGate = TurnSettleGate()
                animateRows {
                    pendingUser = nil
                    live = nil
                }
                return .clearedIdleProvisional

            case .repurposedPendingPromotion(_, _, let pendingPromotion, let droppedRedirects, let addedCaptions, let dropped):
                pendingAuthorityVerification = nil
                dropDeferredRedirects(droppedRedirects)
                cancelOwnedRedirects(forTurnID: liveID, delegationID: nil)
                for captionText in addedCaptions { captionsByText[captionText] = .fromQueue }
                if let dropped { giveBackDropped(dropped) }
                if let stale = pendingAttachPromotion {
                    pendingAttachPromotion = nil
                    giveBackDropped(stale.toDropped())
                }
                pendingAttachPromotion = pendingPromotion
                gatewayQueueUncertain = false
                animateRows { pendingUser = nil }
                isRemoteTurn = true
                return .repurposedBehindRemote

            case .awaitStartVerification:
                if attempt == 0, executionFence.generation(for: liveID) != nil || live?.isFinished == true {
                    continue
                }
                pendingAuthorityVerification = (liveID, submittedPrompt, item, resumeSessionID)
                return .awaitingStart

            case .failedClosed(_, let droppedRedirects):
                pendingAuthorityVerification = nil
                dropDeferredRedirects(droppedRedirects)
                return .failedClosed
            }
        }
        return .awaitingStart
    }

    /// Hermes didn't start a turn for the message (`SubmitAnswer`, `docs/chat.md` §4c). It holds it
    /// behind a turn running in this chat, or in the gateway's own queue, and sends it as a turn of
    /// its own later; or it put it into the running turn. The turn on screen, if there is one, is
    /// Hermes's, never this message's: it carries on as a turn this device didn't start.
    private func hermesTook(_ outcome: SubmitAnswer, item: QueuedFollowUp) {
        ConnectionLog.logger.notice("chat: Hermes didn't start a turn for a message (\(String(describing: outcome), privacy: .public))")
        pendingAuthorityVerification = nil
        let provisionalLiveID = live?.turn.id
        let isDelegatedVoice = item.voice?.aside != nil
        let repurposed: LiveDelegationBridge.RepurposedProvisionalTurn? = isDelegatedVoice
            ? LiveDelegationBridge.RepurposedProvisionalTurn.from(outcome: outcome, text: item.text, heldToken: UUID())
            : nil
        if let provisionalLiveID {
            let result = voiceTurnControl.repurposeProvisional(
                turnID: provisionalLiveID,
                heldToken: repurposed?.heldToken
            )
            dropDeferredRedirects(result.droppedRedirects)
            // Cancel any already-in-flight socket redirects bound to the provisional turn (any
            // deferred steers carried onto `repurposed.heldToken` stay pending until promotion).
            cancelOwnedRedirects(forTurnID: provisionalLiveID, delegationID: nil)
        }
        animateRows {
            pendingUser = nil
            // In the tray until its turn starts; Hermes sends it after the one running.
            if outcome.isQueued { holdOnGateway(item.line, item: item, voiceRedirectToken: repurposed?.heldToken) }
        }
        if let provisionalLiveID, let repurposed {
            repurposedProvisionalTurns[provisionalLiveID] = repurposed
        }
        if outcome == .steered || outcome == .redirected {
            addSteer(item.text, wasRedirect: outcome == .redirected)
        }
        switch outcome {
        case .queuedBehindTurn, .steered, .redirected:
            // A turn runs here: the one on screen is it. Its message is read from the live session.
            isRemoteTurn = true
            turnGate.take()
            Task { await readRemoteTurn() }
        case .queuedOnGateway, .voiceStopped, .started, .admitted:
            // Nothing runs here for it: the gateway's turn reaches this socket only as the start and
            // end of this message's own, which then shows as a turn of its own.
            isBotTurnOpen = false
            isRemoteTurn = false
            turnGate = TurnSettleGate()
            animateRows { live = nil }
        }
    }

    /// The gateway's words for a voice message the device heard none in (`POST
    /// /api/audio/transcribe`), asked for again while the gateway is away or busy: the message
    /// waits meanwhile, kept on the device. "" when it heard none or couldn't: the message then goes
    /// with the recording alone, as Hermes can still reach it, and the bubble says why.
    private func gatewayWords(for voice: FileAttachment, roster: BotRoster) async -> String {
        let transcripts = VoiceTranscripts.shared
        transcripts.set(.pending, for: voice.name)
        isTranscribingVoice = true
        defer { isTranscribingVoice = false }
        // Not with Hermes until its words are: quitting the app meanwhile loses nothing.
        outgoingIsKept = true
        saveOutbox()
        var attempt = 0
        trying: while !Task.isCancelled {
            if !roster.isConnected {
                markWaiting()
                guard await roster.untilConnected() else { break trying }
            }
            let result: Result<String, any Error>
            do {
                result = .success(try await roster.backendClient.transcribe(voice.data, mimeType: "audio/mp4", profile: gatewayProfile, timeout: 300))
            } catch {
                result = .failure(error)
            }
            switch VoiceTranscription.outcome(of: result) {
            case .settled(let state):
                transcripts.set(state, for: voice.name)
                if case .failed = state {
                    ConnectionLog.logger.notice("chat: the gateway couldn't transcribe a voice message; it goes with the recording alone")
                }
                return state.words
            case .tryAgain:
                attempt += 1
                markWaiting()
                do { try await Task.sleep(for: SendFailure.pause(before: attempt)) } catch { break trying }
            case .cancelled:
                break trying
            }
        }
        transcripts.set(nil, for: voice.name)
        return ""
    }

    /// The gateway's words fill in the voice message's bubble, and go with it if it's kept.
    private func heardVoiceWords(_ words: String) {
        guard !words.isEmpty else { return }
        lastUserText = words
        animateRows { pendingUser?.text = words }
        outgoing?.message.text = words
        if outgoingIsKept || delivery == .waiting { saveOutbox() }
    }

    /// Uploads a file for the next prompt and returns what goes into the prompt for it: a PDF's
    /// pages go as images (`pdf.attach`, which needs pdftoppm on the gateway), anything else, or
    /// a PDF the gateway can't render or Hermes 1.0 (no `pdf.attach`), as an `@file:` reference
    /// (`file.attach`).
    private func attach(_ file: FileAttachment, runtime: String, roster: BotRoster, staged: inout StagedImages) async throws -> String {
        // The file goes whole in one socket frame, and a Hermes before 0.23.1 closes the socket on a
        // frame over 16 MiB: the message would never arrive, and a Bot Chat would try again forever.
        if file.data.count > FileUpload.olderHermesLimit {
            let version = await roster.hermesVersion(waitingUpTo: .seconds(5))
            if file.data.count > FileUpload.limit(hermesVersion: version) {
                throw FileRefusal.tooLargeForThisHermes(name: file.name)
            }
        }
        // Hermes 1.0's session authority has no `pdf.attach`: a PDF goes as a file there.
        if file.isPDF, (try? await roster.sessionAuthority()) != true {
            do {
                let result = try await roster.request("pdf.attach", mediaParams(runtime: runtime, [
                    "content_base64": .string(file.data.base64EncodedString()),
                    "filename": .string(file.name),
                ]), timeout: .seconds(120))
                if result["attached"]?.boolValue != false {
                    staged.staged(result) // its pages go as photos
                    return AttachedFiles.pdfNote(name: file.name)
                }
            } catch where FileRefusal(name: file.name, refusing: error) == nil {
                // A lost session or socket is the send's to handle, not a reason to go as a file.
                throw error
            } catch {
                // No pdftoppm on the gateway, or a PDF over its 50 MB: it goes as a file instead.
            }
            // Either way the PDF still goes, but its pages weren't read, so the person is told
            // (`docs/errors.md` §10.1, `file.pdfAttach`).
            attachProblems.append(.attachPDFText(name: file.name))
        }
        let result: JSONValue
        do {
            result = try await roster.request("file.attach", mediaParams(runtime: runtime, [
                "data_url": .string(file.dataURL),
                "name": .string(file.name),
            ]), timeout: .seconds(120))
        } catch {
            // Hermes's own words are an exception's text ("[Errno 28] …"): say it plainly, with the
            // file's name (`docs/composer.md` §2). Anything else is the send's to handle.
            throw FileRefusal(name: file.name, refusing: error) ?? error
        }
        return result["ref_text"]?.stringValue ?? "@file:\(result["path"]?.stringValue ?? file.name)"
    }

    /// Bot Chats never reset: `/new` compacts the conversation instead, like Desktop. A gateway
    /// with the session authority (Hermes 1.0) compacts only through `session.mutate` and answers
    /// the old `session.compress` -32601; an older one keeps that call
    /// (`docs/sessions-and-models.md` §3).
    private func compactBotChat(runtime: String, wasReset: Bool) async throws {
        guard let roster else { return }
        pendingUser = nil
        apply(.status(String(localized: "Compacting context…")))
        let result: JSONValue
        do {
            if let mutation = try await roster.sessionMutation(profile: gatewayProfile, timeout: .seconds(300)) {
                result = try await mutation.apply(sessionID: runtime, operation: "compress", payload: [:])
            } else {
                result = try await roster.request("session.compress", ["session_id": .string(runtime)], timeout: .seconds(300))
            }
        } catch where error is GatewayRPCError || error is SessionMutation.Refusal {
            // docs/errors.md §8.6 list.compact: Hermes answered and didn't compact. A socket that
            // dropped goes back to the send, which waits for it.
            live = nil
            showBanner(.compactFailed(cause: problem(error, .backend))) { [weak self] in
                self?.start(text: "/compact", images: [], files: [])
            }
            return
        }
        let compaction = SessionMutation.Compaction(result: result)
        let headline = compaction.text ?? String(localized: "Compacted the conversation.")
        live = nil
        // A compaction that removed nothing leaves the stored rows as they were. Read like any
        // catch-up, so messages scrolled to stay.
        if compaction.changed, botName != nil, let stored = sessionID, let transcript = try? await fetchLatest(stored) {
            apply(transcript)
        }
        let note = wasReset
            ? String(localized: "Bot Chats are one continuous conversation, so this one was compacted instead. \(headline)")
            : headline
        appendLocal(.notice(Notice(id: "compact-\(UUID().uuidString)", kind: "compaction", text: note)))
        completedTurns += 1
        if workspace?.currentConversation === self { ChatSounds.play(.received) }
    }

    private func waitForBotTurn() async {
        guard live != nil, live?.isFinished == false || settleFallback != nil else { return }
        // Hermes just answered the send: the quiet is counted from here.
        heardAt = .now
        watchQuietTurn()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                // Never strand an earlier waiter.
                botTurnDone?.resume()
                botTurnDone = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.settle() }
        }
    }

    private func finishBotTurn() async {
        let generation = botTurnGeneration
        defer {
            if botTurnGeneration == generation {
                isBotTurnOpen = false
                // Its quiet watch ends with it, unless a turn started meanwhile works on.
                if live?.isFinished != false {
                    quietTurnWatch?.cancel()
                    quietTurnWatch = nil
                    pendingAuthorityVerification = nil
                    dropDeferredRedirects(voiceTurnControl.clearLiveTurn())
                }
            }
        }
        endDelivery()
        if roster != nil || workspace?.client != nil || gatewayRoster != nil {
            await finishTurn { try await self.fetchLatest($0) }
        }
    }

    /// A normal chat's runtime id over the gateway: resume its stored session, or create one
    /// (with this chat's model and effort) and file it in the sidebar.
    private func ensureChatRuntime() async throws -> String {
        guard let roster = gatewayRoster else { throw GatewaySocket.Failure.notConnected }
        if sessionID != nil {
            return try await attachForSend()
        }
        // A project's folder; without one the gateway uses its default (No Project).
        let placement = placement ?? workspace?.projects.defaultPlacement
        let cwd: String? = if let placement { try await workspace?.projects.resolveFolder(for: placement) } else { nil }
        let chat = SessionWire.NewChat(
            requestKey: newChatCreateKey, profile: gatewayProfile, model: model?.model, provider: model?.provider,
            reasoningEffort: reasoningEffort?.rawValue, cwd: cwd, title: newChatTitle
        )
        // In the shape the socket's gateway takes (`docs/chat.md` §2): the old one on Hermes Agent
        // 1.0 would turn the socket's prompts into requests a Bot's answer never reaches.
        let created = try await roster.request { SessionCall(method: "session.create", params: SessionWire.create(chat, sessionAuthority: $0)) }
        guard let runtime = created["session_id"]?.stringValue, let stored = created["stored_session_id"]?.stringValue else {
            throw Problem.undecodable(method: "session.create")
        }
        runtimeSessionID = runtime
        replayCursor = ReplayCursor()
        appliedRunSettings = RunSettings(model: model, effort: reasoningEffort)
        modelFollow.sent(model)
        roster.attach(self)
        sessionID = stored
        stableKey = stored
        waitingChatCreated(stored)
        if let workspace { inspectorStore?.restore(chatKey: stored, workspaceID: workspace.id) }
        if let info = LiveWorkspace(info: created["info"]) { liveWorkspace = info }
        sessionReported(created["info"])
        workspace?.projects.placed(storedID: stored, in: placement?.projectID)
        apply(.sessionChanged(stored))
        workspace?.adopt(self, session: HermesSession(id: stored, title: newChatTitle))
        return runtime
    }

    /// The profile or gateway baseline model when `model == nil`.
    var effectiveBaselineModel: ModelSelection? {
        if isBotChat, let botName, let bot = (roster ?? workspace?.roster)?.bot(named: botName),
           let botModel = bot.model, !botModel.isEmpty {
            return ModelSelection(provider: bot.provider ?? "", model: botModel)
        }
        return workspace?.gatewayDefaultModel
    }

    /// Applies a session model switch or reset over `session.mutate` (`operation: "model"`) on the
    /// session authority, or `config.set` (`key: "model"`) on pre-authority gateways.
    private func sendSessionModelChange(
        runtime: String,
        roster: BotRoster,
        selection: ModelSelection?,
        confirmToken: String? = nil,
        confirmExpensive: Bool = false
    ) async throws -> JSONValue {
        if let mutation = try await roster.sessionMutation(profile: gatewayProfile) {
            let payload = selection.map {
                SessionWire.modelMutationPayload(model: $0.model, provider: $0.provider, confirmToken: confirmToken)
            } ?? SessionWire.modelResetPayload
            return try await mutation.apply(sessionID: runtime, operation: "model", payload: payload)
        }
        let call = selection.map {
            SessionWire.legacyModelConfig(sessionID: runtime, model: $0.model, provider: $0.provider,
                                          profile: gatewayProfile, confirmExpensive: confirmExpensive)
        } ?? SessionWire.legacyModelResetConfig(sessionID: runtime, profile: gatewayProfile)
        return try await roster.request(call.method, call.params)
    }

    /// The chat's model and reasoning effort, set on its gateway session when they change.
    private func applyRunSettings(runtime: String, roster: BotRoster) async {
        let baseline = effectiveBaselineModel
        let wanted = RunSettings(model: model ?? baseline, effort: reasoningEffort)
        guard wanted != appliedRunSettings else {
            // The turn goes with what the session already has, the gateway's default included, so a
            // pick made here is settled and the chat follows other devices again.
            modelFollow.sent(appliedRunSettings?.model)
            lastTurnModelSelection = appliedRunSettings?.model ?? baseline
            return
        }
        let previous = appliedRunSettings
        var applied = wanted
        // A switch the gateway didn't take leaves the chat with what it had, and says so: the
        // message still goes (`docs/errors.md` §15.2).
        var notApplied: [(setting: String, error: any Error)] = []
        var modelSwitched = false

        let needsModelSwitch = model != nil && model != previous?.model
        let needsModelReset = model == nil && previous?.model != nil && previous?.model != baseline
        let needsEffortResetToAuto = reasoningEffort == nil && previous?.effort != nil

        if let model, needsModelSwitch {
            var result: JSONValue?
            do {
                result = try await sendSessionModelChange(runtime: runtime, roster: roster, selection: model)
                let needsConfirm = result?["confirm_required"]?.boolValue == true
                    || result?["status"]?.stringValue == "confirmation_required"
                if !needsConfirm {
                    modelSwitched = true
                }
            } catch {
                notApplied.append((model.shortName, error))
                applied.model = previous?.model
            }
            if result?["confirm_required"]?.boolValue == true || result?["status"]?.stringValue == "confirmation_required" {
                // Hermes held the switch back (an expensive model): this message goes with the model
                // the chat had, and the person decides about the new one.
                let message = result?["confirm_message"]?.stringValue ?? result?["warning"]?.stringValue ?? ""
                modelConfirmation = ModelConfirmation(
                    selection: model,
                    message: message,
                    confirmToken: result?["confirm"]?.stringValue
                )
                self.model = previous?.model
                applied.model = previous?.model
            }
        } else if needsModelReset {
            do {
                _ = try await sendSessionModelChange(runtime: runtime, roster: roster, selection: nil)
                modelSwitched = true
                applied.model = baseline
            } catch {
                notApplied.append((baseline?.shortName ?? String(localized: "default model"), error))
                applied.model = previous?.model
            }
        } else if needsEffortResetToAuto {
            do {
                if try await roster.sessionAuthority() {
                    let call = SessionWire.reasoningConfig(sessionID: runtime, value: "reset", profile: gatewayProfile)
                    _ = try await roster.request(call.method, call.params)
                } else {
                    // Legacy `config.set reasoning` only accepts concrete levels; re-applying the
                    // session's active model (or resetting to default) re-resolves Auto reasoning.
                    let call = model.map {
                        SessionWire.legacyModelConfig(sessionID: runtime, model: $0.model, provider: $0.provider,
                                                      profile: gatewayProfile, confirmExpensive: true)
                    } ?? SessionWire.legacyModelResetConfig(sessionID: runtime, profile: gatewayProfile)
                    _ = try await roster.request(call.method, call.params)
                    modelSwitched = true
                }
            } catch {
                notApplied.append((String(localized: "Auto reasoning"), error))
                applied.effort = previous?.effort
            }
        }

        // Switching a model resets session reasoning in Hermes (`agent.switch_model`), so re-apply
        // any non-nil reasoning effort whenever the model changed or the effort itself changed.
        if let reasoningEffort, (reasoningEffort != previous?.effort || modelSwitched) {
            do {
                let call = SessionWire.reasoningConfig(sessionID: runtime, value: reasoningEffort.rawValue, profile: gatewayProfile)
                _ = try await roster.request(call.method, call.params)
            } catch {
                notApplied.append((String(localized: "\(reasoningEffort == .off ? "off" : reasoningEffort.rawValue) reasoning"), error))
                applied.effort = previous?.effort
            }
        }
        appliedRunSettings = applied
        modelFollow.sent(applied.model)
        lastTurnModelSelection = applied.model ?? baseline
        if let first = notApplied.first {
            showBanner(Problem.runSettingNotApplied(first.setting, cause: problem(first.error, .backend)).withoutButtons)
        }
    }

    /// Persists a Bot's default model through `profiles.configure` (preserving Hermes's expensive-model
    /// confirmation handshake) and saves its default reasoning effort locally.
    func saveBotDefault(model selection: ModelSelection?, effort: ReasoningEffort?, onSaved: @escaping @MainActor () -> Void) {
        guard isBotChat, let botName, let workspace else { return }
        let targetRoster = roster ?? workspace.roster
        guard let targetRoster else { return }
        Task {
            if let selection {
                do {
                    if let confirmMessage = try await targetRoster.configureBotModel(botName, selection: selection, confirmExpensive: false) {
                        modelConfirmation = ModelConfirmation(
                            selection: selection,
                            message: confirmMessage,
                            targetBotName: botName,
                            savedBotEffort: effort
                        )
                        return
                    }
                } catch {
                    showBanner(Problem.runSettingNotApplied(selection.shortName, cause: problem(error, .backend)).withoutButtons)
                    return
                }
            }
            BotModelDefaults.saveEffort(effort, gateway: workspace.bot.id, bot: botName)
            pickModel(nil)
            reasoningEffort = effort
            if let runtime = runtimeSessionID, appliedRunSettings?.model != selection || appliedRunSettings?.effort != effort {
                await applyRunSettings(runtime: runtime, roster: targetRoster)
            }
            onSaved()
        }
    }

    /// The person picked the chat's model on this device: it wins over another device's pick for
    /// this device's next message (`docs/sessions-and-models.md` §4).
    func pickModel(_ selection: ModelSelection?) {
        model = selection
        modelFollow.picked()
    }

    /// The chat's row in the chat list named its model (`HermesSession.model`).
    func sessionRowReported(model reported: String?) {
        guard !isBotChat, let reported else { return }
        follow(ChatModelFollow.Report(model: reported, source: .row))
    }

    /// The socket's session info (`session.resume`, `session.create`, `session.info`) named the
    /// session's model and provider.
    private func sessionReported(_ info: JSONValue?) {
        guard !isBotChat, let reported = info?["model"]?.stringValue else { return }
        follow(ChatModelFollow.Report(model: reported, provider: info?["provider"]?.stringValue),
               running: info?["running"]?.boolValue == true)
    }

    /// Takes the reported model when another device picked it; silently, as the title shows it.
    private func follow(_ report: ChatModelFollow.Report, running: Bool = false) {
        guard let adopted = modelFollow.reported(report, current: model, options: workspace?.modelOptions,
                                                 turnRunning: running || isWorking) else { return }
        model = adopted
    }

    /// The model and provider a session's info names, as the chat would send them.
    private static func reportedModel(_ info: JSONValue?) -> ModelSelection? {
        guard let model = info?["model"]?.stringValue, !model.isEmpty,
              let provider = info?["provider"]?.stringValue, !provider.isEmpty else { return nil }
        return ModelSelection(provider: provider, model: model)
    }

    /// The reasoning effort a session's info names, when pinned on the session.
    private static func reportedEffort(_ info: JSONValue?) -> ReasoningEffort? {
        info?["reasoning_effort"]?.stringValue.flatMap(ReasoningEffort.init(rawValue:))
    }

    /// The person confirmed the model Hermes asked about: switch for the next message (or save as
    /// the Bot's profile default when confirming `Save to <Bot>`).
    func confirmModel(_ confirmation: ModelConfirmation) {
        modelConfirmation = nil
        if let targetBotName = confirmation.targetBotName, let workspace, let targetRoster = roster ?? workspace.roster {
            Task {
                do {
                    _ = try await targetRoster.configureBotModel(targetBotName, selection: confirmation.selection, confirmExpensive: true)
                    BotModelDefaults.saveEffort(confirmation.savedBotEffort, gateway: workspace.bot.id, bot: targetBotName)
                    pickModel(nil)
                    reasoningEffort = confirmation.savedBotEffort
                    if let runtime = runtimeSessionID {
                        _ = try? await sendSessionModelChange(
                            runtime: runtime,
                            roster: targetRoster,
                            selection: confirmation.selection,
                            confirmToken: confirmation.confirmToken,
                            confirmExpensive: true
                        )
                        if let effort = confirmation.savedBotEffort {
                            let call = SessionWire.reasoningConfig(sessionID: runtime, value: effort.rawValue, profile: gatewayProfile)
                            _ = try? await targetRoster.request(call.method, call.params)
                        }
                        appliedRunSettings = RunSettings(model: confirmation.selection, effort: confirmation.savedBotEffort)
                        lastTurnModelSelection = confirmation.selection
                    }
                } catch {
                    showBanner(Problem.runSettingNotApplied(confirmation.selection.shortName, cause: problem(error, .backend)).withoutButtons)
                }
            }
            return
        }
        model = confirmation.selection
        guard let runtime = runtimeSessionID, let roster = gatewayRoster else { return }
        Task {
            do {
                _ = try await sendSessionModelChange(
                    runtime: runtime,
                    roster: roster,
                    selection: confirmation.selection,
                    confirmToken: confirmation.confirmToken,
                    confirmExpensive: true
                )
                appliedRunSettings = RunSettings(model: confirmation.selection, effort: appliedRunSettings?.effort)
                modelFollow.sent(confirmation.selection)
                lastTurnModelSelection = confirmation.selection
            } catch {
                // The next message asks again; say why this one didn't switch (`docs/errors.md` §15.2).
                showBanner(Problem.runSettingNotApplied(confirmation.selection.shortName, cause: problem(error, .backend)).withoutButtons)
            }
        }
    }

    /// Events for this chat, routed by the roster.
    func receive(_ event: GatewayEvent) {
        heardAt = .now
        // Helpers report on this session, during the turn and after it (background delegation):
        // their team card keeps its own state and never reopens the turn.
        if event.type.hasPrefix("subagent.") {
            helpers.receive(event)
            return
        }
        if event.type == "tool.start" || event.type == "tool.complete", event.payload["name"]?.stringValue == "delegate_task" {
            helpers.delegationEvent(event)
        }
        // A widget was made or updated: its payload rides in the result (`docs/widgets.md` §2).
        if event.type == "tool.complete", event.payload["name"]?.stringValue == WidgetToolResult.widgetTool {
            receiveWidgetResult(event.payload["result"])
        }
        // A background process started: its step shows it.
        if event.type == "tool.complete", ["terminal", "message_agent"].contains(event.payload["name"]?.stringValue ?? "") {
            linkStartedProcess(event.payload)
        }
        // A file changed: localhost Previews reload, open files and Changes catch up.
        if event.type == "tool.complete", let raw = event.payload["inline_diff"]?.stringValue, let diff = InlineDiff.unified(raw) {
            inspectorStore?.filesChanged(paths: Self.diffPaths(diff))
        }
        // Hermes tells no one else when a device answers a request: while a card is up and the
        // chat moves on, ask which requests it still waits on (`RequestSync`).
        if !shownRequestCards.isEmpty, !["request.cancel", "connection.request", "connection.update"].contains(event.type) {
            scheduleRequestSync()
        }
        switch event.type {
        case "request.cancel":
            let id = event.payload["id"]?.stringValue
            // Only withdrawing the approval on the card clears it (the turn reads that as answered);
            // a withdrawn one still waiting its turn just leaves the queue.
            let isShownApproval = event.payload["method"]?.stringValue == "approval" && id != nil && pendingApproval?.gatewayRequestID == id
            withdrawRequest(id: id, method: event.payload["method"]?.stringValue, reason: event.payload["reason"]?.stringValue)
            if !isShownApproval { return }
        case "connection.request":
            if let request = HermesRequest.connection(from: event.payload) { receive(request) }
            return
        case "connection.update":
            updateConnection(event.payload)
            return
        case "session.info":
            if let yolo = event.payload["yolo"]?.boolValue, yolo != allowsEverything { allowsEverything = yolo }
            // A message waiting in the gateway's own queue (`SubmitAnswer.queuedOnGateway`).
            if let pending = GatewayQueue.pendingOnGateway(in: event.payload), pending.count != waitingOnGateway {
                waitingOnGateway = pending.count
            }
            // A move (`session.workspace.move`) or `session.cwd.set` names the new folder.
            if let info = LiveWorkspace(info: event.payload), info != liveWorkspace { liveWorkspace = info }
            // Another device switched this chat's model (`config.set`).
            sessionReported(event.payload)
        case "review.summary":
            if let text = event.payload["text"]?.stringValue.flatMap(ReviewNote.text) { noteReview(text) }
            return
        case "message.reaction":
            if let row = event.payload["row_id"].flatMap({ $0.stringValue ?? $0.truncatedIntValue.map(String.init) }),
               case .array(let list)? = event.payload["reactions"] {
                reactions["m\(row)"] = list.compactMap { $0["emoji"]?.stringValue }
            }
            return
        case "background.complete":
            let id = event.payload["task_id"]?.stringValue ?? UUID().uuidString
            let answer = event.payload["text"]?.stringValue ?? ""
            if finishBackground(taskID: id, answer: answer) { return }
            let noticeID = "background-\(id)"
            backgroundResults[noticeID] = (backgroundPrompts[id] ?? "", answer)
            appendLocal(.notice(Notice(id: noticeID, kind: "background", text: answer)))
            return
        case "agent.terminal.output":
            guard let id = event.payload["process_id"]?.stringValue else { return }
            let chunk = event.payload["chunk"]?.stringValue ?? ""
            if processTracker[id] != nil {
                pendingOutput[id, default: ""] += chunk
                if outputFlush == nil {
                    outputFlush = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled else { return }
                        self?.flushOutput()
                    }
                }
            } else if !clearedProcesses.contains(id) {
                processTracker.receiveOutput(chunk, for: id)
                publishProcesses(force: true)
                inspector.processOutput(id)
                // Its name, folder and the call that started it.
                Task { await refreshProcesses() }
            }
            return
        case "terminal.close":
            // Hermes closed the Terminal tab (`close_terminal`). Not an exit: the process keeps
            // running, in the list and the chip (`docs/background-processes.md` §1).
            if let id = event.payload["process_id"]?.stringValue {
                processTracker.terminalClosed(id)
                inspector.terminalClosed(id)
            }
            return
        case "status.update" where event.payload["kind"]?.stringValue == "process":
            // A process Hermes watches ended or matched (`notify_on_complete`): look again. Its text
            // is for Hermes, which answers in its next turn, never a line here.
            Task { await refreshProcesses() }
            if GatewayTurnDecoder.isProcessNotice(event.payload["text"]?.stringValue ?? "") { return }
        // Hermes's browser tools, run by this app's browser (`docs/web.md` §6).
        case "browser.controller.command", "browser.controller.cancel":
            inspectorIfLoaded?.browserIfLoaded?.receive(BrowserControlFrame(method: event.type, params: event.payload))
            return
        // Hermes opens and closes the Inspector's Preview (`desktop_preview`) and reveals its panes.
        case "preview.open":
            if let url = event.payload["url"]?.stringValue, !url.isEmpty {
                inspector.previewOpen(url: url, label: event.payload["label"]?.stringValue)
            }
            return
        case "preview.close":
            inspector.previewClose(url: event.payload["url"]?.stringValue ?? "")
            return
        case "pane.reveal":
            if let pane = event.payload["pane"]?.stringValue { inspector.paneReveal(pane) }
            return
        case "preview.restart.complete":
            inspectorStore?.previewServerRestarted()
            return
        case "preview.restart.progress":
            return
        default:
            break
        }
        if event.type == "btw.complete" {
            let id = event.payload["task_id"]?.stringValue ?? ""
            let answer = event.payload["text"]?.stringValue ?? ""
            if let index = asides.firstIndex(where: { $0.id == id }) {
                asides[index].answer = answer
            } else {
                asides.append(Aside(id: id, question: event.payload["question"]?.stringValue ?? "", answer: answer))
            }
            return
        }
        if event.type == "session.replay_gap" {
            // Hermes stopped sending this socket the chat's events: it fell too far behind. The
            // chat attaches again, replays what Hermes still holds and takes the rest from the
            // stored chat (`docs/chat.md` §2).
            live?.noteGap()
            botChatReconnected()
            return
        }
        if event.type == "session.reclaimed" {
            // The gateway put this idle chat to sleep; the next message resumes it.
            isResting = true
            runtimeSessionID = nil
            replayCursor = ReplayCursor()
            nextTurn = NextTurnHold()
            appliedRunSettings = nil
            if !items.isEmpty {
                addReceipt(String(localized: "This chat was resting · it picks up where you left off"), symbol: "moon.zzz")
            }
            return
        }
        if catchUpBuffer != nil {
            catchUpBuffer?.append(event)
            return
        }
        // Replays and live delivery can overlap after a reconnect: apply each event once.
        guard replayCursor.admit(event) else { return }
        // An approval or question Hermes Agent 0.23 asks, or stopped waiting on, as a session
        // event: its card is raised or taken down like a server request's.
        if let prompt = SessionPromptEvent(event) {
            receive(prompt)
            return
        }
        // The next turn's, while the last one still finishes: it starts once that one has handed over.
        if nextTurn.holds(.event(event), startsTurn: Self.turnEvents.contains(event.type), turnEnded: turnHasEnded) {
            releaseNextTurn()
            return
        }
        applyTurnEvent(event)
    }

    /// The turn on screen has ended and is being finished: a turn that starts now is the next one.
    private var turnHasEnded: Bool {
        live?.isFinished == true || (live == nil && isFinishing)
    }

    /// The next turn's events held while the last one finished (`NextTurnHold`), once it has
    /// handed over: they start that turn, in order, as if they came now. A carried-over steer or a
    /// message the gateway held shows as its message (`takeExpectedFromGateway`), never as missed.
    private func releaseNextTurn() {
        guard live == nil, !isFinishing else { return }
        if nextTurn.isHolding {
            let held = nextTurn.release()
            LoadTrace.mark(stableKey ?? "?", "next turn: \(held.count) events held while the last one finished")
            for item in held {
                switch item {
                case .event(let event):
                    // A turn after that one, all inside the finish: it waits for that one's end in turn.
                    if nextTurn.holds(item, startsTurn: Self.turnEvents.contains(event.type), turnEnded: turnHasEnded) { continue }
                    applyTurnEvent(event)
                case .approval(let approval):
                    receive(approval)
                }
            }
        }
        if live == nil, let pending = pendingAttachPromotion {
            beginRemoteTurn(promoteExpected: true, executionGeneration: pending.executionGeneration)
            Task { await readRemoteTurn() }
        }
    }

    private func applyTurnEvent(_ event: GatewayEvent) {
        // Every event, a turn on screen or not: the chat's model switches span its turns.
        let decoded = modelSwitches.filter(GatewayTurnDecoder.decode(event))
        for case .modelSwitch(.fallback(let route)) in decoded.map(\.event) { modelFollow.fellBack(to: route.fallback) }
        if live == nil {
            guard Self.turnEvents.contains(event.type), !isFinishing else { return }
            beginRemoteTurn(promoteExpected: !gatewayQueueUncertain, executionGeneration: event.executionGeneration)
            Task { await readRemoteTurn() }
        }
        if connectionNote != nil { connectionNote = nil }
        if Self.turnEvents.contains(event.type) || event.type == "message.complete" {
            executionFence.event(event.executionGeneration, turn: live?.turn.id)
            turnGate.take()
            endDelivery()
        }
        if Self.turnEvents.contains(event.type),
           let pending = pendingAuthorityVerification,
           pending.turnID == live?.turn.id {
            pendingAuthorityVerification = nil
            Task { [weak self] in
                await self?.correlateAuthorityAdmission(
                    liveID: pending.turnID,
                    submittedPrompt: pending.submittedPrompt,
                    item: pending.item,
                    resumeSessionID: pending.resumeSessionID
                )
            }
        }
        for item in decoded {
            switch item.event {
            case .settled:
                // Idle before Hermes took the prompt (it builds a chat's agent first): not the end.
                if turnGate.settles { settle() }
            case .titleChanged:
                if !isBotChat { workspace?.titleChanged(in: self) }
            case .held(let hold):
                turnHeld(hold)
            default:
                trackSteers(item.event)
                applyToLive(item)
            }
        }
        if live?.isFinished == true, settleFallback == nil {
            // Older backends may not send the settle; don't wait forever for it.
            settleFallback = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.settle()
            }
        }
    }

    /// The files a unified diff touches (`+++ b/path`).
    static func diffPaths(_ diff: String) -> [String] {
        diff.split(separator: "\n").compactMap { line in
            guard line.hasPrefix("+++ ") else { return nil }
            var path = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
            if path == "/dev/null" { return nil }
            if path.hasPrefix("b/") { path.removeFirst(2) }
            return path
        }
    }

    /// An approval the backend asked for (a server→client request).
    func receive(_ approval: ApprovalRequest) {
        // Asked by the next turn while the last one still finishes: it waits with that turn's events.
        if nextTurn.holds(.approval(approval), startsTurn: true, turnEnded: turnHasEnded) {
            releaseNextTurn()
            return
        }
        if live == nil {
            beginRemoteTurn(promoteExpected: !gatewayQueueUncertain)
            Task { await readRemoteTurn() }
        }
        // Parallel tool calls ask at once: keep the others waiting behind the card.
        if let current = pendingApproval, current.id != approval.id {
            if !waitingApprovals.contains(where: { $0.id == approval.id }) { waitingApprovals.append(approval) }
            return
        }
        apply(.approvalRequested(approval))
    }

    // MARK: Requests (docs/quick-actions.md)


    /// Turns "allow everything in this chat" on or off (`config.set yolo`, session scope).
    /// The receipt shows once Hermes took the setting; otherwise it goes back as it was and the
    /// banner says why (`docs/errors.md` §8.4 approve.yolo).
    func setAllowsEverything(_ on: Bool) {
        let was = allowsEverything
        allowsEverything = on
        let again: @MainActor () -> Void = { [weak self] in self?.setAllowsEverything(on) }
        guard let roster = gatewayRoster else {
            allowsEverything = was
            showBanner(.allowAllFailed(on: on, cause: .answerNotSent(gateway: gatewayName)), retry: again)
            return
        }
        Task {
            do {
                let runtime = try await ensureRuntime()
                let profile = gatewayProfile
                _ = try await roster.request { authority in
                    SessionWire.yoloConfig(sessionID: runtime, on: on, profile: profile, sessionAuthority: authority)
                }
                addReceipt(on ? String(localized: "Everything is allowed in this chat") : String(localized: "Commands ask again in this chat"), symbol: on ? "bolt.shield" : "shield")
            } catch {
                if allowsEverything == on { allowsEverything = was }
                showBanner(.allowAllFailed(on: on, cause: problem(error, .backend)), retry: again)
            }
        }
    }

    /// Deny, then tell Hermes why (a Steer Now while the turn runs).
    func deny(_ approval: ApprovalRequest, saying note: String) {
        respond(to: approval, with: .deny)
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        runCommand("steer", argument: text)
    }

    /// Every approval waiting, the card's first.
    var approvalQueue: [ApprovalRequest] {
        (pendingApproval.map { [$0] } ?? []) + waitingApprovals
    }

    /// Everything waiting on the person, approvals first: what the dock steps through.
    var waitingItems: [WaitingItem] {
        WaitingItem.all(approvals: approvalQueue, requests: requests)
    }

    /// The request a card or the dock shows: the one stepped to, else the oldest. An approval
    /// still takes the card first.
    var shownRequest: HermesRequest? {
        if case .request(let request)? = WaitingItem.shown(waitingItems, selected: shownWaitingID)?.item { return request }
        return requests.first
    }

    /// Where Send takes the composer's words while something waits on the person
    /// (`ComposerRoute`, `docs/quick-actions.md` §1 and §7): the answer to the question on show,
    /// or a message, and why.
    var composerRoute: ComposerRoute {
        // Editing a sent or queued message is never an answer.
        guard editing == nil, editingQueued == nil else { return .none }
        let shown = WaitingItem.shown(waitingItems, selected: shownWaitingID)?.item
        var steps: ClarifySteps?
        if case .request(let request)? = shown { steps = clarifySteps[request.id] }
        return ComposerRoute.decide(shown: shown, steps: steps, draft: ComposerRoute.Draft(
            hasAttachments: !attachments.isEmpty || !files.isEmpty,
            hasQuote: !replyingTo.isEmpty,
            isCommand: draftCommand != nil || draft.trimmingCharacters(in: .whitespaces).hasPrefix("/")
        ))
    }

    /// The strip that says where the draft goes when Send won't answer the question on show
    /// (`composerNotAnswer`); HermesKit decides when it shows (`ComposerRoute.strip`).
    var composerNotAnswerStrip: ComposerNotAnswerStrip? {
        composerRoute.strip(hasDraftText: hasDraftText, sendNextPicked: followUpMode == .sendNext)
            .map { ComposerNotAnswerStrip($0, mode: followUpMode) }
    }

    /// The card's steps for `request`, as the card and the composer share them.
    func steps(for request: HermesRequest) -> ClarifySteps? {
        guard case .clarify(let questions) = request.kind, questions.count > 1 else { return nil }
        if let steps = clarifySteps[request.id], steps.questions == questions { return steps }
        return ClarifySteps(questions: questions)
    }

    /// Sends what's in the composer as the answer to the question on show, by its id, the way the
    /// card's own field does; on a card of several questions it saves the step on show, and the
    /// last sends them all. Both transports answer through `answer(_:with:receipt:)`.
    private func sendComposerAnswer() -> Bool {
        let route = composerRoute
        guard route.answers, case .request(let request)? = WaitingItem.shown(waitingItems, selected: shownWaitingID)?.item else { return false }
        let said = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !said.isEmpty else { return false }
        switch route {
        case .answer:
            guard let result = route.answer(said) else { return false }
            draft = ""
            answer(request, with: result, receipt: String(localized: "Answered · \(said)"))
        case .answerStep(let number, let count, _):
            guard var steps = steps(for: request) else { return false }
            draft = ""
            if steps.record(said) {
                answerSteps(request, steps)
            } else {
                steps.savedFromComposer = true
                clarifySteps[request.id] = steps
                AccessibilityNotification.Announcement(String(localized: "Answer saved. Question \(number + 1) of \(count).")).post()
            }
        case .none, .message, .command:
            return false
        }
        return true
    }

    /// Sends every answer of a card of several questions, from the card or the composer.
    func answerSteps(_ request: HermesRequest, _ steps: ClarifySteps) {
        let given = steps.given
        let receipt = given.isEmpty
            ? String(localized: "Skipped · \(ClarifySteps.short(steps.questions[0].question))")
            : String(localized: "Answered · \(given.joined(separator: " · "))")
        answer(request, with: steps.result, receipt: receipt)
    }

    /// Who's asking, for card headers: "Hermes", or the Bot.
    var askerName: String {
        if let botName { return roster?.bot(named: botName)?.title ?? botName }
        return "Hermes"
    }

    func receive(_ request: HermesRequest) {
        guard !requests.contains(where: { $0.id == request.id }) else { return }
        moveCards { requests.append(request) }
    }

    private func receive(_ prompt: SessionPromptEvent) {
        switch prompt {
        case .asked(let asked):
            if let card = sessionPrompts.ask(asked) { raise(card) }
        case .settled(let id, _):
            if let ending = sessionPrompts.settle(id) { takeDownSessionPrompt(id, ending: ending) }
        }
    }

    private func raise(_ card: SessionPromptCard) {
        switch card {
        case .approval(let approval): receive(approval)
        case .question(let request): receive(request)
        }
    }

    /// Hermes stopped waiting on session prompt `id` while its card was up here: it goes, saying
    /// whether it was answered on another device or ran out of time.
    private func takeDownSessionPrompt(_ id: String, ending: SessionPrompts.Ending) {
        let isApproval = pendingApproval?.gatewayRequestID == id || waitingApprovals.contains { $0.gatewayRequestID == id }
        if let shown = pendingApproval, shown.gatewayRequestID == id { apply(.approvalResolved(requestID: shown.requestID)) }
        withdrawRequest(id: id, method: isApproval ? "approval" : nil, reason: ending == .timedOut ? "timeout" : "resolved")
    }

    /// Sends the card's answer. `receipt` is the line left in the chat; never put a secret in it.
    /// `reported` hears what became of a question's answer, for a Needs You row that sent it
    /// (`docs/inbox.md` §5a).
    func answer(_ request: HermesRequest, with result: JSONValue, receipt: String?, symbol: String = "checkmark.circle",
                reported: (@MainActor (AnswerOutcome) -> Void)? = nil) {
        // A double tap answers once.
        guard requests.contains(where: { $0.id == request.id }) else {
            reported?(.failed)
            return
        }
        // Archive and Start Fresh is taking the chat away: the card stays until it's over.
        guard !holdsForFreshStart else {
            reported?(.failed)
            return
        }
        // A `/v1/runs` turn's question goes back over HTTP, whatever else this gateway talks.
        if runQuestions.owns(request.id) {
            answerRunQuestion(request, with: result, receipt: receipt, symbol: symbol, reported: reported)
            return
        }
        guard let roster = gatewayRoster else {
            // A question's answer waits on this device and goes when Bot Mode is back, like any
            // answer the socket couldn't take (`docs/errors.md` §8.4 approve.noRoster). Anything
            // else stays on its card to be answered.
            switch request.kind {
            case .clarify, .choose: break
            default:
                showBanner(.answerNotSent(gateway: gatewayName))
                reported?(.failed)
                return
            }
            moveCards { requests.removeAll { $0.id == request.id } }
            answers.record(id: request.id, result: result, summary: Self.title(of: request))
            answers.finishSending(request.id, sent: false)
            if let receipt { addReceipt(receipt, symbol: symbol, question: SettledQuestion.local(request: request, result: result)) }
            addQueuedReceipt(for: request.id)
            reported?(.queued)
            return
        }
        moveCards { requests.removeAll { $0.id == request.id } }
        connectionStates[request.id] = nil
        let carriesSecret = request.kind.carriesSecret
        // A password or code's receipt waits until it went. A question's answer stays next to it
        // (`SettledQuestion`); a secret's never does.
        if let receipt, !carriesSecret { addReceipt(receipt, symbol: symbol, question: SettledQuestion.local(request: request, result: result)) }
        switch request.kind {
        case .clarify, .choose:
            // Kept until Hermes has it, like an approval (`AnswerLedger`).
            sendAnswer(result, to: request.id, about: Self.title(of: request), roster: roster, reported: reported)
        case .secret, .sudo, .vaultUnlock, .vaultSaveLogin, .vaultCode:
            // A password or key is never kept for later: with no socket to take it now, the card
            // comes back to be answered again.
            Task {
                // Never sent to a request Hermes stopped waiting on.
                guard await stillWaitsOn(request.id) else {
                    addReceipt(String(localized: "Not sent · already answered on another device"), symbol: "info.circle")
                    return
                }
                if await roster.respond(to: request.id, result: result) {
                    if let receipt { addReceipt(receipt, symbol: symbol) }
                    return
                }
                if !requests.contains(where: { $0.id == request.id }) { moveCards { requests.append(request) } }
                banner = .answerNotSent(gateway: gatewayName)
            }
        case .connection:
            // The card left above; it comes back with the cause when Hermes didn't take the answer
            // (`docs/errors.md` §8.4 approve.connectionCard).
            let again: @MainActor () -> Void = { [weak self] in self?.answer(request, with: result, receipt: receipt, symbol: symbol) }
            Task {
                do {
                    guard let runtime = runtimeSessionID else { throw GatewaySocket.Failure.notConnected }
                    _ = try await roster.request("connection.respond", [
                        "owner": .object(["type": .string("session"), "session_id": .string(runtime)]),
                        "op_id": .string(request.id),
                        "result": result,
                    ])
                } catch {
                    if !requests.contains(where: { $0.id == request.id }) { moveCards { requests.append(request) } }
                    showBanner(.connectionAnswerFailed(problem(error, .backend)), retry: again)
                }
            }
        }
    }

    /// The line an answer kept on this device leaves (`docs/errors.md` §8.4 approve.queued). If it
    /// still waits two minutes later, the line adds why the gateway or Bot Mode is away, in the
    /// words their own rows use (§5, §7.2).
    private func addQueuedReceipt(for requestID: String) {
        let notice = Notice(id: "receipt-\(UUID().uuidString)", kind: "receipt:clock",
                            text: Problem.answerQueued(gateway: gatewayName).receiptLine)
        addReceipt(notice)
        queuedCause[requestID]?.cancel()
        queuedCause[requestID] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled, let self else { return }
            queuedCause[requestID] = nil
            guard answers.holds(requestID),
                  let cause = gatewayRoster?.state.problem ?? workspace?.problem else { return }
            retextReceipt(notice.id, to: Problem.answerQueued(gateway: gatewayName, cause: cause).receiptLine)
        }
    }

    /// Rewrites a receipt this chat added, wherever it sits now.
    private func retextReceipt(_ id: String, to text: String) {
        func retexted(_ item: TranscriptItem) -> TranscriptItem? {
            guard case .notice(var notice) = item, notice.id == id, notice.text != text else { return nil }
            notice.text = text
            return .notice(notice)
        }
        for (index, item) in turnReceipts.enumerated() {
            if let item = retexted(item) { turnReceipts[index] = item }
        }
        for (index, item) in heldReceipts.enumerated() {
            if let item = retexted(item) { heldReceipts[index] = item }
        }
        for (index, local) in localItems.enumerated() {
            if let item = retexted(local.item) { localItems[index].item = item }
        }
        for (index, item) in items.enumerated() {
            if let item = retexted(item) { items[index] = item }
        }
    }

    /// `connection.respond`'s result: a status (and values) per target.
    static func connectionResult(_ answers: [String: (String, [String: JSONValue])]) -> JSONValue {
        .object(["targets": .array(answers.sorted { $0.key < $1.key }.map { name, answer in
            var target: [String: JSONValue] = ["name": .string(name), "status": .string(answer.0)]
            if !answer.1.isEmpty { target["env"] = .object(answer.1) }
            return .object(target)
        })])
    }

    /// Answers a connection but keeps its card, which then follows `connection.update` (OAuth).
    /// One that didn't go says why on the banner (`docs/errors.md` §8.4 approve.connectionCard).
    func respondToConnection(_ request: HermesRequest, targets: [String: (String, [String: JSONValue])]) async {
        do {
            guard let roster = gatewayRoster, let runtime = runtimeSessionID else { throw GatewaySocket.Failure.notConnected }
            _ = try await roster.request("connection.respond", [
                "owner": .object(["type": .string("session"), "session_id": .string(runtime)]),
                "op_id": .string(request.id),
                "result": Self.connectionResult(targets),
            ])
        } catch {
            showBanner(.connectionAnswerFailed(problem(error, .backend))) { [weak self] in
                Task { await self?.respondToConnection(request, targets: targets) }
            }
        }
    }

    /// Signs in through the browser for a connection card, then tells Hermes the browser came back
    /// (`connectors.operation.wake`): the same flow as Settings → Apps and Tools. The card keeps
    /// following `connection.update`.
    func signIn(_ request: HermesRequest, at url: URL) async {
        let back = await BrowserSignIn.shared.open(url)
        do {
            guard let roster = gatewayRoster, let runtime = runtimeSessionID else { throw GatewaySocket.Failure.notConnected }
            _ = try await roster.request("connectors.operation.wake", [
                "owner": .object(["type": .string("session"), "session_id": .string(runtime)]),
                "op_id": .string(back?.connectionDoneOperation ?? request.id),
            ])
        } catch {
            // The card keeps waiting on a sign-in Hermes never heard about (`docs/errors.md` §15.2);
            // signing in again from the card is the retry, so the banner has no Try Again.
            showBanner(Problem.connectionAnswerFailed(problem(error, .backend)).withoutButtons)
        }
    }

    func skip(_ request: HermesRequest) {
        answer(request, with: request.skipResult, receipt: String(localized: "Skipped · \(Self.title(of: request))"), symbol: "arrow.uturn.forward.circle")
    }

    /// Answers several approvals the same way (the batch card).
    /// Answers the approvals the card showed (`shown`, their ids): one that arrived after it drew
    /// waits for its own answer.
    func respondToAll(with choice: ApprovalChoice, shown: [String]) {
        let all = approvalQueue.filter { shown.contains($0.id) }
        waitingApprovals.removeAll { shown.contains($0.id) }
        // One receipt for the answers Hermes has, written half a second after the first lands. Each
        // answer that doesn't go says so on the banner, with its card back (`docs/errors.md` §8.4).
        let batch = ApprovalBatch()
        for approval in all {
            respond(to: approval, with: choice, inBatch: { [weak self] in
                guard batch.answers.land(approval) else { return }
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(500))
                    let landed = batch.answers.flush()
                    guard let self, let first = landed.first else { return }
                    self.addApprovalReceipt(for: first, choice: choice, count: landed.count)
                }
            })
        }
    }

    /// Allow All's answers, counted as they land (`LandedAnswers`).
    private final class ApprovalBatch {
        var answers = LandedAnswers<ApprovalRequest>()
    }

    private func showNextApproval() {
        guard pendingApproval == nil, !waitingApprovals.isEmpty else { return }
        let next = waitingApprovals.removeFirst()
        apply(.approvalRequested(next))
    }

    /// Hermes withdrew a request (`request.cancel`): clear only its card, and say why.
    private func withdrawRequest(id: String?, method: String?, reason: String?) {
        guard let id else { return }
        answers.forget(id)
        let receipt = Self.withdrawalReceipt(reason)
        var matched = false
        // A question keeps its place in the chat, with how the wait ended.
        let question = requests.first { $0.id == id }.flatMap { request in
            Self.withdrawalOutcome(reason, request: request).flatMap { SettledQuestion.withdrawn(request: request, outcome: $0) }
        }
        if requests.contains(where: { $0.id == id }) {
            moveCards { requests.removeAll { $0.id == id } }
            connectionStates[id] = nil
            matched = true
        }
        if waitingApprovals.contains(where: { $0.gatewayRequestID == id }) {
            waitingApprovals.removeAll { $0.gatewayRequestID == id }
            matched = true
        }
        if method == "approval", pendingApproval?.gatewayRequestID == id {
            matched = true
            DispatchQueue.main.async { [weak self] in self?.showNextApproval() }
        }
        if matched, let receipt { addReceipt(receipt.text, symbol: receipt.symbol, question: question) }
    }

    /// How a question's wait ended, by `request.cancel`'s reason, as its item says it.
    private static func withdrawalOutcome(_ reason: String?, request: HermesRequest) -> SettledQuestion.Outcome? {
        switch reason {
        case "timeout": .timedOut(after: request.deadline.map { $0.timeIntervalSince(request.receivedAt) })
        case "resolved": .elsewhere
        case "interrupted": .interrupted
        default: nil
        }
    }

    /// The line a card leaves when Hermes stops waiting on it, by `request.cancel`'s reason
    /// (`docs/quick-actions.md` §1); none for a reason without one.
    private static func withdrawalReceipt(_ reason: String?) -> (text: String, symbol: String)? {
        switch reason {
        case "timeout": (String(localized: "Hermes stopped waiting · no answer in time"), "clock")
        case "resolved": (String(localized: "Answered on another device"), "checkmark.circle.fill")
        case "interrupted": (String(localized: "Cancelled · you stopped this reply"), "stop.circle")
        default: nil
        }
    }

    /// The request cards up in this chat that Hermes lists in `open_requests` (connection requests
    /// are tracked by their own operation, not here).
    private var shownRequestCards: [RequestSync.Card] {
        // A `/v1/runs` turn's question is Hermes's run's, not the socket's: the socket never lists
        // it, and its card comes and goes with the run (`RunQuestions`).
        // Nor does it list Hermes Agent 0.23's session prompts: they end with `<kind>.settled`.
        let cards = requests.filter {
            if case .connection = $0.kind { false } else { !runQuestions.owns($0.id) && !sessionPrompts.owns($0.id) }
        }.map { RequestSync.Card(id: $0.id, deadline: $0.deadline) }
        let approvals = ([pendingApproval].compactMap { $0 } + waitingApprovals).compactMap(\.gatewayRequestID)
            .filter { !sessionPrompts.owns($0) }
        return cards + approvals.map { RequestSync.Card(id: $0) }
    }

    /// Takes down the cards for requests Hermes no longer waits on: answered on another device,
    /// or past their deadline (`docs/quick-actions.md` §1).
    private func takeDownEndedRequests(open: Set<String>) {
        let ended = RequestSync.ended(shown: shownRequestCards, open: open, answeredHere: Set(answers.entries.map(\.id)))
        for (id, ending) in ended {
            let isApproval = pendingApproval?.gatewayRequestID == id || waitingApprovals.contains { $0.gatewayRequestID == id }
            // The turn stops waiting for the approval on its card too.
            if let shown = pendingApproval, shown.gatewayRequestID == id { apply(.approvalResolved(requestID: shown.requestID)) }
            withdrawRequest(id: id, method: isApproval ? "approval" : nil, reason: ending == .timedOut ? "timeout" : "resolved")
        }
    }

    private func scheduleRequestSync() {
        guard requestSyncTask == nil else { return }
        requestSyncTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self else { return }
            if let open = await self.openRequestIDs() { self.takeDownEndedRequests(open: open) }
            self.requestSyncTask = nil
        }
    }

    /// The requests Hermes still waits on in this chat (`session.events.since` lists them; it only
    /// reads), or nil when it can't be asked.
    private func openRequestIDs() async -> Set<String>? {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID,
              let result = await quietly("session.events.since", { try await eventsSince(replayCursor, runtime: runtime, on: roster) })
        else { return nil }
        return RequestSync.openIDs(result["open_requests"])
    }

    /// `session.events.since` for this chat's live session. The session authority finds a Bot's
    /// session only in its profile, so it's named there; older gateways never took it.
    private func eventsSince(_ cursor: ReplayCursor, runtime: String, on roster: BotRoster) async throws -> JSONValue {
        let profile = gatewayProfile
        return try await roster.request {
            SessionCall(method: "session.events.since", params: cursor.sinceParams(sessionID: runtime, profile: $0 ? profile : nil))
        }
    }

    /// Whether Hermes still waits on request `id`; true when it can't be asked (the answer then
    /// goes as before, kept until an attach shows how it went).
    private func stillWaitsOn(_ id: String) async -> Bool {
        // The list never names Hermes Agent 1.0's relay requests (`RequestSync.isListed`).
        guard RequestSync.isListed(id), let open = await openRequestIDs() else { return true }
        if !open.contains(id) { takeDownEndedRequests(open: open) }
        return open.contains(id)
    }

    private func updateConnection(_ payload: JSONValue) {
        guard let opID = payload["op_id"]?.stringValue else { return }
        if case .array(let targets)? = payload["targets"] {
            for target in targets {
                guard let name = target["name"]?.stringValue, let state = target["state"]?.stringValue ?? target["status"]?.stringValue else { continue }
                connectionStates[opID, default: [:]][name] = state
            }
        }
        if payload["settled"]?.boolValue == true, let request = requests.first(where: { $0.id == opID }) {
            moveCards { requests.removeAll { $0.id == opID } }
            // Say what happened to each target (pending, initiated, connected, skipped, failed,
            // expired, not_connected), not "Connected" whatever the outcome.
            let states = connectionStates[opID] ?? [:]
            let connected = states.filter { $0.value == "connected" }.keys.sorted()
            let missed = states.filter { $0.value != "connected" && $0.value != "skipped" }.keys.sorted()
            if !connected.isEmpty, missed.isEmpty {
                addReceipt(String(localized: "Connected · \(connected.formatted(.list(type: .and)))"), symbol: "checkmark.seal.fill")
            } else if !connected.isEmpty {
                addReceipt(String(localized: "Connected \(connected.formatted(.list(type: .and))) · \(missed.formatted(.list(type: .and))) didn't connect"), symbol: "checkmark.seal")
            } else if !missed.isEmpty {
                addReceipt(String(localized: "Didn't connect · \(missed.formatted(.list(type: .and)))"), symbol: "xmark.seal")
            } else if states.isEmpty {
                addReceipt(String(localized: "Connected · \(Self.title(of: request))"), symbol: "checkmark.seal.fill")
            } else {
                addReceipt(String(localized: "Skipped · \(Self.title(of: request))"), symbol: "xmark.seal")
            }
        }
    }

    /// Hermes's self-review goes on the reply it reviewed (`ReviewNote.reviewed`): the turn ending
    /// now, carried over to its stored rows as it hands over, or one already in the chat.
    private func noteReview(_ text: String) {
        guard let target = ReviewNote.reviewed(in: items, live: live?.turn) else { return }
        if live?.turn.id == target {
            live?.turn.review = text
        } else {
            turnOverlays[target, default: TurnOverlay()].review = text
            applyOverlays()
        }
    }

    /// `question` is the question the receipt settled: it shows as the settled item, in the reply
    /// of its turn, rather than as a line.
    private func addReceipt(_ text: String, symbol: String, question: SettledQuestion? = nil) {
        var notice = Notice(id: "receipt-\(UUID().uuidString)", kind: "receipt:\(symbol)", text: text)
        notice.question = question
        addReceipt(notice)
    }

    private func addReceipt(_ notice: Notice) {
        // A question answered after the reply finished, before the chat reloaded, still belongs
        // to that turn: the reload files it after the turn's message.
        if live.map({ !$0.isFinished }) ?? false || (notice.question != nil && live != nil) {
            turnReceipts.append(.notice(notice))
        } else if notice.question != nil, heldOver != nil {
            heldReceipts.append(.notice(notice))
            items.append(.notice(notice))
        } else {
            appendLocal(.notice(notice))
        }
    }

    /// The answer to question `requestID` never reached Hermes: its item says so in place
    /// (`notSent`), rather than with a second line. False when no item of this chat shows it.
    @discardableResult
    private func markNotSent(_ requestID: String, _ reason: SettledQuestion.NotSentReason) -> Bool {
        func markedQuestion(_ question: SettledQuestion) -> SettledQuestion? {
            guard question.requestID == requestID else { return nil }
            var question = question
            question.outcome = .notSent(reason)
            return question
        }
        func markedItem(_ item: TranscriptItem) -> TranscriptItem? {
            switch item {
            case .notice(var notice):
                guard let question = notice.question.flatMap(markedQuestion) else { return nil }
                notice.question = question
                return .notice(notice)
            case .assistant(var turn):
                guard let index = turn.questions.firstIndex(where: { $0.requestID == requestID }),
                      let question = markedQuestion(turn.questions[index]) else { return nil }
                turn.questions[index] = question
                return .assistant(turn)
            default:
                return nil
            }
        }
        var found = false
        for (index, item) in turnReceipts.enumerated() {
            if let item = markedItem(item) { turnReceipts[index] = item; found = true }
        }
        for (index, item) in heldReceipts.enumerated() {
            if let item = markedItem(item) { heldReceipts[index] = item }
        }
        for (index, local) in localItems.enumerated() {
            if let item = markedItem(local.item) { localItems[index].item = item }
        }
        for (index, item) in items.enumerated() {
            if let item = markedItem(item) { items[index] = item; found = true }
        }
        return found
    }

    private func addApprovalReceipt(for approval: ApprovalRequest, choice: ApprovalChoice, count: Int = 1) {
        if approval.isMemorySave {
            // "Save to memory?" answered: no command was run, nothing to add to Chat Permissions.
            switch choice {
            case .deny: addReceipt(String(localized: "Not saved · \(approval.memoryText)"), symbol: "xmark.circle")
            case .session: addReceipt(String(localized: "Saving to memory in this chat · \(approval.memoryText)"), symbol: "brain")
            default: addReceipt(String(localized: "Saved to memory · \(approval.memoryText)"), symbol: "brain")
            }
            return
        }
        if let fill = approval.paymentFill {
            // "Filled your card on amazon.com" / "Not filled": the card's name, never its number.
            addReceipt(choice == .deny ? String(localized: "Not filled · \(fill.label) on \(fill.site)") : String(localized: "Fill allowed · \(fill.label) on \(fill.site)"),
                       symbol: choice == .deny ? "xmark.circle" : "creditcard")
            return
        }
        let subject = count > 1 ? String(localized: "\(count) commands") : approval.summary
        switch choice {
        case .once:
            addReceipt(String(localized: "Allowed once · \(subject)"), symbol: "checkmark.circle")
        case .session:
            let scope = approval.description ?? approval.patternKeys.first?.replacingOccurrences(of: "_", with: " ") ?? subject
            if !sessionGrants.contains(scope) { sessionGrants.append(scope) }
            addReceipt(Notice(id: "receipt-\(UUID().uuidString)", kind: "receipt:session", text: String(localized: "Allowed in this chat · \(scope.lowercased())")))
        case .always:
            addReceipt(String(localized: "Always allowed · \(subject)"), symbol: "checkmark.shield")
        case .deny:
            addReceipt(String(localized: "Denied · \(subject)"), symbol: "xmark.circle")
        }
    }

    /// The card's title, for receipts.
    static func title(of request: HermesRequest) -> String {
        switch request.kind {
        case .clarify(let questions): questions.first?.question ?? String(localized: "Question")
        case .secret(let envVar, _): envVar
        case .sudo: String(localized: "Administrator password")
        case .vaultUnlock(_, let name): String(localized: "Unlock \(name ?? "password manager")")
        case .vaultSaveLogin(_, let site): String(localized: "Save a login for \(site ?? "this site")")
        case .vaultCode(let site, _): String(localized: "Code for \(site ?? "sign-in")")
        case .choose(let choice): choice.question
        case .connection(let connection): connection.targets.map(\.name).formatted(.list(type: .and))
        }
    }

    /// - Parameter continuingStored: the stored rows that stop partway are this turn's (Hermes takes
    ///   one writer per chat), so it carries on from them as one turn instead of settling them as
    ///   done and starting a second one below (`LiveTurn.joining`). Off when the attach says the
    ///   turn running answers another message than the one stored last.
    private func beginRemoteTurn(
        startedAt: Date? = nil,
        continuingStored: Bool = true,
        promoteExpected: Bool = true,
        executionGeneration: Int? = nil
    ) {
        // A turn running on the gateway answers "how did it end?" (and "did Hermes get it?").
        unconfirmed = nil
        if turnError?.canRetry == false { turnError = nil }
        midTurnWatch?.cancel()
        midTurnWatch = nil
        if !continuingStored { settleStoredTurn() }
        reopenHeldTurn()
        let canConsumePending = VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(
            pendingAttachPromotion,
            for: executionGeneration
        )
        let effectiveGeneration = executionGeneration ?? (canConsumePending ? pendingAttachPromotion?.executionGeneration : nil)
        var promotedTokensForLive: [UUID] = []
        animateRows {
            let joined = LiveTurn.joining(items, sessionID: sessionID, startedAt: startedAt)
            if joined.rest.count != items.count { items = joined.rest }
            live = joined.live
            redirectedParts = []
            promotedTokensForLive = takeExpectedFromGateway(
                promoteExpected: promoteExpected && (pendingAttachPromotion == nil || canConsumePending),
                consumePendingAttach: canConsumePending
            )
        }
        if let live { turnBaseline = (live.turn.id, newestBeforeTurn, Set(items.map(\.id))) }
        if let effectiveGeneration {
            executionFence.resumed(effectiveGeneration, turn: live?.turn.id)
        }
        isRemoteTurn = true
        // Its events come over the socket, so a steer goes there too.
        turnUsesGateway = true
        // A turn of its own, even right after one of this device's: that one's end, still being
        // finished, clears only its own opening (`finishBotTurn`).
        if isBotTurnOpen { botTurnGeneration &+= 1 }
        isBotTurnOpen = true
        turnGate.take()
        applyRemoteVoiceControl(liveID: live?.turn.id, promotedTokensForLive: promotedTokensForLive)
        // Its events come only over the socket, which can go quiet without closing (`QuietTurn`).
        heardAt = .now
        heldAtSend = nil
        watchQuietTurn()
    }

    private func applyRemoteVoiceControl(liveID: String?, promotedTokensForLive: [UUID]) {
        let remoteControl = voiceTurnControl.beginRemoteTurn(
            liveID: liveID,
            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
            promotedTokensForLive: promotedTokensForLive
        )
        dropDeferredRedirects(remoteControl.droppedRedirects)
        if remoteControl.shouldStopImmediately {
            stop(voiceOnlyRedirects: true)
        } else {
            for deferred in remoteControl.redirectsToDispatch {
                redirect(deferred.text, aside: deferred.aside, delegationID: deferred.delegationID,
                         isDelegatedVoice: true, redirectToken: deferred.token)
            }
        }
    }

    /// Binds a proven live-attach promotion directly onto the surviving `live` turn when catch-up
    /// replay did not settle the finished predecessor into a new `beginRemoteTurn()` (e.g. a
    /// runtime change or truncated replay), and immediately executes its pending Stop or Steer.
    private func applyPendingAttachPromotionIfLive() {
        guard let live, !turnHasEnded, let pending = pendingAttachPromotion else { return }
        pendingAttachPromotion = nil
        let result = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
            pending,
            into: live.turn.id,
            promotedHeldTurns: &promotedHeldTurns,
            withdrawnHeldTokens: &withdrawnHeldTokens
        )
        applyPromotedExpectedUI(result)
        if let generation = pending.executionGeneration {
            executionFence.promoted(generation, turn: live.turn.id)
        }
        turnUsesGateway = true
        turnGate.take()
        applyRemoteVoiceControl(liveID: live.turn.id, promotedTokensForLive: result.promotedTokens)
    }

    /// A turn started elsewhere while this chat was open: another device, a routine, another Bot.
    /// Its events carry no message, so the live session is asked for it (`session.activate`, which
    /// keeps the other device attached too, or `session.resume` on a gateway with the session
    /// authority, `SessionWire`) and it shows at once (`docs/chat.md` §2).
    private func readRemoteTurn() async {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID, let turnID = live?.turn.id else { return }
        let profile = gatewayProfile
        guard let snapshot = await quietly("session.activate", {
                  try await roster.request(timeout: .seconds(20)) {
                      SessionWire.readLiveTurn(sessionID: runtime, profile: profile, sessionAuthority: $0)
                  }
              })
        else { return }
        if snapshot["running"]?.boolValue == false,
           live?.turn.id == turnID,
           live?.isFinished == false,
           !isFinishing,
           !turnHasEnded,
           let stale = pendingAttachPromotion {
            pendingAttachPromotion = nil
            giveBackDropped(stale.toDropped())
        }
        guard VoiceHeldTurnCoordinator.shouldApplyRemoteTurnRead(
                  requestedTurnID: turnID,
                  currentLiveTurnID: live?.turn.id,
                  liveIsFinished: live?.isFinished ?? true,
                  isFinishing: isFinishing,
                  turnHasEnded: turnHasEnded,
                  snapshotRunning: snapshot["running"]?.boolValue,
                  snapshotGeneration: snapshot["execution_generation"]?.truncatedIntValue,
                  turnGeneration: executionFence.generation(for: turnID)
              )
        else { return }
        let inflight = InflightTurn(snapshot: snapshot)
        let runningPrompt = GatewayQueue.runningPrompt(in: snapshot)
        let rawQueuedPrompts = GatewayQueue.queuedPrompts(in: snapshot)
        var promotedPendingAttach = false
        if pendingAttachPromotion != nil {
            switch VoiceHeldTurnCoordinator.reconcilePendingAttachPromotionOnRead(
                pending: &pendingAttachPromotion,
                liveTurnID: turnID,
                inflightUser: runningPrompt,
                rawQueuedPrompts: rawQueuedPrompts,
                snapshotGeneration: snapshot["execution_generation"]?.truncatedIntValue,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            ) {
            case .promoted(let result):
                promotedPendingAttach = true
                applyPromotedExpectedUI(result)
                if let generation = snapshot["execution_generation"]?.truncatedIntValue {
                    executionFence.resumed(generation, turn: turnID)
                }
                applyRemoteVoiceControl(liveID: turnID, promotedTokensForLive: result.promotedTokens)
            case .dropped(let dropped):
                giveBackDropped(dropped)
            case .preserved:
                break
            }
        }
        if !promotedPendingAttach, gatewayQueueUncertain {
            let hasQueueInfo = GatewayQueue.hasQueueInfo(in: snapshot)
            let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: snapshot)
            let displayPrompts = rawQueuedPrompts.map { $0.isEmpty ? String(localized: "Photo") : $0 }
            switch VoiceHeldTurnCoordinator.reconcileRemoteTurnRead(
                liveTurnID: turnID,
                inflightUser: runningPrompt,
                rawQueuedHead: rawQueuedPrompts.first,
                displayHead: displayPrompts.first,
                rawQueuedPrompts: rawQueuedPrompts,
                displayPrompts: displayPrompts,
                usesAuthorityPending: usesAuthorityPending,
                hasQueueInfo: hasQueueInfo,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            ) {
            case .promoted(let result, let keepQueueUncertain, let skippedDropped):
                gatewayQueueUncertain = keepQueueUncertain
                if let skippedDropped { giveBackDropped(skippedDropped) }
                applyPromotedExpectedUI(result)
                if let generation = snapshot["execution_generation"]?.truncatedIntValue {
                    executionFence.resumed(generation, turn: turnID)
                }
                applyRemoteVoiceControl(liveID: turnID, promotedTokensForLive: result.promotedTokens)
            case .reconciled(let attached):
                gatewayQueueUncertain = false
                for captionText in attached.addedCaptionTexts {
                    captionsByText[captionText] = .fromQueue
                }
                if let dropped = attached.dropped {
                    giveBackDropped(dropped)
                }
            case .preservedUncertain:
                break
            }
        }
        if let inflight { adopt(inflight) }
    }

    /// What the live session says of a turn this device didn't start: the message it answers (until
    /// the stored chat has it, which under turn isolation is only once the turn's process starts)
    /// and the reply so far, for a device that joins partway (`docs/chat.md` §2).
    private func adopt(_ inflight: InflightTurn) {
        guard isRemoteTurn, live != nil, !isFinishing else { return }
        switch inflight.reading(id: "local-\(UUID().uuidString)") {
        case .message(let entry):
            if pendingUser == nil, !inflight.isStored(in: items) { animateRows { pendingUser = entry } }
        case .notice(let notice):
            // A finished process, a heartbeat, helpers' results: shown as the stored chat will show
            // them, never as the person's message (`docs/chat.md` §2a).
            if redirectedParts.isEmpty, !inflight.isStored(in: items) { animateRows { redirectedParts = [.notice(notice)] } }
        case .nothing:
            break
        }
        if let live, !inflight.assistant.isEmpty, live.pendingText.isEmpty, live.turn.steps.isEmpty, live.turn.answer.isEmpty {
            apply(.textDelta(inflight.assistant))
        }
        // The run's own start (`turn_started_at`): the live count and the final "Worked for" agree.
        if let started = inflight.startedAt, live?.turn.startedAt != started { live?.turn.startedAt = started }
    }

    /// The turn is over on the backend.
    private func settle() {
        settleFallback?.cancel()
        settleFallback = nil
        guard let live else { return }
        if !live.isFinished {
            if isStopping {
                self.live?.markStopped()
            } else {
                // Idle without the turn's end (it ended while the socket was down, the gateway
                // restarted): how it ended is read from the stored chat, and until that shows it
                // the turn stays as it last was, never finished (`heldTurn`, `recoverHeldTurn`).
                self.live?.settleUnheard()
            }
        }
        if let botTurnDone {
            self.botTurnDone = nil
            botTurnDone.resume()
        } else if isRemoteTurn {
            isRemoteTurn = false
            Task { await finishBotTurn() }
        }
    }

    /// Arms the stuck-turn check while a turn flag holds the chat with nothing streaming, and
    /// disarms it as soon as one streams or the flags clear (`StuckTurn`, `docs/chat.md` §4b).
    private func watchStuckTurn() {
        guard StuckTurn.holds(isTurnOpen: isBotTurnOpen, isFinishing: isFinishing, isWorking: isWorking) else {
            stuckTurnWatch?.cancel()
            stuckTurnWatch = nil
            return
        }
        // Over the API server alone there's no gateway to ask; its reads end by their timeouts.
        guard stuckTurnWatch == nil, gatewayRoster != nil else { return }
        let heldSince = Date.now
        let newestBefore = SessionTranscript.newestID(rawMessages)
        stuckTurnWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: StuckTurn.grace)
                guard !Task.isCancelled, let self,
                      StuckTurn.holds(isTurnOpen: isBotTurnOpen, isFinishing: isFinishing, isWorking: isWorking) else { return }
                let running = await gatewayRunning()
                guard !Task.isCancelled,
                      StuckTurn.holds(isTurnOpen: isBotTurnOpen, isFinishing: isFinishing, isWorking: isWorking) else { return }
                switch StuckTurn.outcome(running: running, recovering: isFinishing && live?.endedUnheard == true) {
                case .settle:
                    // This check is done: what settling changes may arm the next one.
                    stuckTurnWatch = nil
                    await settleStuckTurn(heldSince: heldSince, newestBefore: newestBefore)
                    return
                case .follow, .askAgain:
                    // Still running (attached now, it streams on here) or not asked: messages wait
                    // in Up Next, and it's asked again after another grace.
                    continue
                }
            }
        }
    }

    /// Looks at the stored chat while a turn works over the socket (this device's, from its send
    /// on, or one started elsewhere) and the socket says nothing (`QuietTurn`, `docs/chat.md` §4b).
    /// A socket can go quiet without closing (a phone asleep as the turn ended, a network that
    /// drops its traffic), and the turn's end then never comes: the header counted "Thinking…"
    /// until the app's cache was cleared. Starting it again replaces the one watching.
    /// - Parameter lookNow: the first look is taken at once (back from the background, where the
    ///   phone heard nothing), not after `QuietTurn.lookEvery`.
    private func watchQuietTurn(lookNow: Bool = false) {
        quietTurnWatch?.cancel()
        runningAskedAt = nil
        quietTurnWatch = Task { [weak self] in
            var wait = !lookNow
            while !Task.isCancelled {
                if wait { try? await Task.sleep(for: QuietTurn.lookEvery) }
                wait = true
                guard !Task.isCancelled, let self, await self.lookAtQuietTurn() else { return }
            }
        }
    }

    /// One look at a turn working over the socket, once it has heard nothing for
    /// `QuietTurn.quietAfter`: the stored chat first, read over HTTP (a quiet socket answers
    /// nothing), then the gateway's `running` when the rows don't settle it and the socket itself
    /// is quiet (`QuietTurn.asksRunning`). While the send still waits for its answer only the
    /// stored chat ends it: Hermes may not have started the turn yet. Returns false once the turn
    /// is over.
    private func lookAtQuietTurn() async -> Bool {
        guard let live, !live.isFinished else { return false }
        // Before the message leaves (uploads, waiting for the Bots) there's nothing to look at yet.
        let submit = submitRace?.id
        guard turnUsesGateway, submit != nil || botTurnDone != nil || isRemoteTurn else { return true }
        guard QuietTurn.isQuiet(heardAt: heardAt), let id = sessionID else { return true }
        let turnID = live.turn.id
        let after = turnBaseline?.turnID == turnID ? turnBaseline?.newest : newestBeforeTurn
        let stored = try? await fetchLatest(id, within: QuietTurn.readTimeout).messages
        var verdict = QuietTurn.verdict(stored: stored, after: after, running: nil, heldAtSend: heldAtSend)
        if verdict == .keep, submit == nil, let roster = gatewayRoster,
           QuietTurn.asksRunning(socketHeard: await roster.socketHeard(within: QuietTurn.quietAfter), lastAsked: runningAskedAt) {
            runningAskedAt = .now
            let running = try? await Self.within(QuietTurn.readTimeout) { await self.gatewayRunning() }
            verdict = QuietTurn.verdict(stored: stored, after: after, running: running ?? nil, heldAtSend: heldAtSend)
        }
        // Something was heard meanwhile, or the turn ended, changed or got its send's answer:
        // this look is stale.
        guard !Task.isCancelled, self.live?.turn.id == turnID, self.live?.isFinished == false,
              submitRace?.id == submit, QuietTurn.isQuiet(heardAt: heardAt)
        else { return self.live?.isFinished == false }
        guard verdict != .keep else { return true }
        ConnectionLog.logger.notice("chat: a turn heard nothing for \(Int(Date.now.timeIntervalSince(self.heardAt)))s\(submit == nil ? "" : " waiting for its send's answer", privacy: .public); the stored chat \(verdict == .settle ? "holds its reply" : "says nothing runs", privacy: .public)")
        if let submit {
            // The send ends from the stored chat (`submitWatched`), and its turn with it.
            resolveSubmit(submit, with: .success(nil))
            return false
        }
        // Its end went unheard: it ends here, and the stored chat says how (`finishTurn`).
        settle()
        return false
    }

    /// `prompt.submit`, patient (`BotRoster.patientTimeout`), that gives way to the stored chat. A
    /// socket that goes quiet before the answer never sends it, while Hermes may have stored the
    /// message and its reply already (`lookAtQuietTurn`). Nil when the stored chat answered
    /// first. The request is left to end on its own then, never cancelled: its answer, if it comes,
    /// changes nothing. Stop still cancels it.
    private func submitWatched(_ submit: PromptSubmitContract, roster: BotRoster) async throws -> JSONValue? {
        let request = Task { try await roster.submitPrompt(submit, timeout: BotRoster.patientTimeout) }
        let race = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONValue?, any Error>) in
                // Never strand an earlier send's wait.
                if let earlier = submitRace { resolveSubmit(earlier.id, with: .failure(CancellationError())) }
                submitRace = (race, continuation)
                Task { self.resolveSubmit(race, with: await request.result.map { Optional($0) }) }
            }
        } onCancel: {
            request.cancel()
        }
    }

    /// Ends the send's wait `race`, once: a later answer to a send already ended does nothing.
    private func resolveSubmit(_ race: UUID, with result: Result<JSONValue?, any Error>) {
        guard let submitRace, submitRace.id == race else { return }
        self.submitRace = nil
        submitRace.continuation.resume(with: result)
    }

    /// Whether a turn runs in this chat on the gateway now: `session.resume`'s `running`, which
    /// also attaches the chat, so a turn still running streams on here. `nil` when it couldn't
    /// be asked.
    private func gatewayRunning() async -> Bool? {
        guard sessionID != nil, gatewayRoster?.isConnected == true else { return nil }
        return await attachGatewayChat()
    }

    /// Nothing runs on the gateway, yet a turn flag held the chat past the grace: the app never
    /// heard that turn end (it ended while the socket was down, past the moment Hermes lets a
    /// detached session go). The flags clear, the chat reads its stored rows, and Up Next sends,
    /// once: a queued message the stored chat already has from since the hold began stays in Up
    /// Next held for a Send, rather than going twice.
    private func settleStuckTurn(heldSince: Date, newestBefore: Int?) async {
        ConnectionLog.logger.notice("chat: a turn held the chat for \(Int(Date.now.timeIntervalSince(heldSince)))s with nothing running on the gateway (open: \(self.isBotTurnOpen, privacy: .public), finishing: \(self.isFinishing, privacy: .public), remote: \(self.isRemoteTurn, privacy: .public)); settled from the stored chat")
        settleFallback?.cancel()
        settleFallback = nil
        // A send of ours waiting for the end it'll never hear goes on: with no live turn left it
        // only clears its own flags.
        if let botTurnDone {
            self.botTurnDone = nil
            botTurnDone.resume()
        }
        isRemoteTurn = false
        if live != nil || pendingUser != nil {
            endDelivery()
            animateRows {
                pendingUser = nil
                redirectedParts = []
                live = nil
            }
        }
        finishingTurn = nil
        isFinishing = false
        isBotTurnOpen = false
        releaseNextTurn()
        // Up Next goes below, once what the stored chat already has is held: not from the load.
        checksQueueAfterLoad = true
        defer { checksQueueAfterLoad = false }
        reload()
        await loadTask?.value
        guard !isWorking, !isFinishing, !isBotTurnOpen else { return }
        for index in queue.indices where !queue[index].isHeld
            && SubmitCheck.arrived(queue[index].text, sentAt: heldSince, knownNewestID: newestBefore, in: rawMessages) {
            queue[index].isHeld = true
            queue[index].note = .mayHaveArrived
        }
        checksQueueAfterLoad = false
        drainQueueIfIdle()
    }

    #if DEBUG
    /// `-HERMES_STUCK_TURN <s>`: the chat holds as a missed turn end leaves it, a turn open on the
    /// gateway with nothing streaming (`docs/chat.md` §4b, `docs/development.md`).
    func holdAsIfATurnEndWasMissed() {
        guard live == nil, !isFinishing else { return }
        isRemoteTurn = true
        isBotTurnOpen = true
    }
    #endif

    private func stopBotTurn(voiceScoped: Bool = false) {
        guard let roster = gatewayRoster, let runtime = runtimeSessionID, turnGate.sent else {
            turnTask?.cancel()
            return
        }
        let turnID = live?.turn.id
        let baseline = turnBaseline?.newest
        let reconnects = reconnectGeneration
        // Hermes ends more than the turn: the chat's helpers and the approval it waited on.
        let helpersRunning = helpers.teams.reduce(0) { $0 + $1.runningCount + $1.waitingCount }
        let approvalWaiting = live?.approval != nil
        Task {
            let outcome: BotStopOutcome
            do {
                outcome = try await roster.interruptPrompt(
                    sessionID: runtime,
                    profile: gatewayProfile,
                    validateBeforeSend: { [weak self] in
                        guard let self else { return false }
                        guard voiceScoped else { return true }
                        return LiveInterruptDispatcher.canDispatchVoiceStop(
                            turnID: turnID,
                            currentLiveTurnID: self.live?.turn.id,
                            currentLiveIsFinished: self.live?.isFinished ?? true,
                            turnHasEnded: self.turnHasEnded,
                            expectedRuntime: runtime,
                            currentRuntime: self.runtimeSessionID,
                            isRemoteTurn: self.isRemoteTurn,
                            promotedVoiceTurnIDs: Set(self.promotedHeldTurns.values),
                            voiceTurnControl: self.voiceTurnControl
                        )
                    }
                ) {
                    guard let turnID else { return nil }
                    return try await stopGeneration(for: turnID, runtime: runtime)
                }
            } catch {
                // The turn ended, or the chat moved on, before Hermes named it: nothing to stop.
                return
            }
            // A refusal says the turn on screen goes on only if the socket hasn't dropped since: a
            // re-attached turn says how it ends with its own events. A queue Hermes cleared still
            // comes back, and a Stop that never got there is still reported, either way.
            let sameSocket = reconnectGeneration == reconnects
            switch outcome {
            case .taken(queueCleared: true):
                // The legacy dispatcher empties its queue with the turn: nothing it held for the
                // next one runs.
                giveBackClearedByStop(baseline: baseline)
                if let line = StopReceipt.line(helpersStopped: helpersRunning, approvalDeclined: approvalWaiting) {
                    addReceipt(line, symbol: "stop.circle")
                }
            case .taken(queueCleared: false):
                // The session authority stops this turn's execution only: its queue runs next, and
                // the chat's helpers keep going, so there's nothing to give back or report.
                break
            case .refused(_, turnGoesOn: false):
                // Hermes answered with a refusal: the chat has nothing running to stop.
                break
            case .refused(_, turnGoesOn: true):
                guard sameSocket, self.live?.turn.id == turnID, self.isWorking else { return }
                self.isStopping = false
                banner = .stopFailed(gateway: gatewayName, reached: true)
                return
            case .unanswered:
                // The stop never got there, or its answer was lost: the turn may still be running,
                // so it isn't shown as stopped (its events, or the next attach, say how it ends).
                if self.live?.turn.id == turnID { self.isStopping = false }
                banner = .stopFailed(gateway: gatewayName, reached: false)
                return
            }
            try? await Task.sleep(for: .seconds(12))
            guard self.live?.turn.id == turnID, self.isWorking, reconnectGeneration == reconnects else { return }
            if outcome == .taken(queueCleared: false) {
                // Hermes ends the turn with its own events; settling here would run ahead of the
                // queued message it starts next.
                self.isStopping = false
            } else {
                self.live?.markStopped()
                self.settle()
            }
        }
    }

    /// The execution Stop names for `turnID` (`ExecutionFence`). A Stop tapped before the turn's
    /// first event waits up to 5 s for Hermes to name it; one whose turn ends meanwhile stops nothing.
    private func stopGeneration(for turnID: String, runtime: String) async throws -> Int {
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            guard live?.turn.id == turnID, live?.isFinished == false, runtimeSessionID == runtime else {
                if live?.turn.id == turnID { isStopping = false }
                throw CancellationError()
            }
            if let generation = executionFence.generation(for: turnID) { return generation }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw GatewaySocket.Failure.missingExecutionGeneration
    }

    /// The execution a steer or a redirect names for `turnID` (`ExecutionFence`), asked only of the
    /// session authority. Like Stop's, it waits up to 5 s for Hermes to name a turn that just
    /// started; a turn that ended meanwhile, or one never named, can't take it, and it goes as the
    /// next message (`SteerOutcome.failed`).
    private func correctionGeneration(for turnID: String?, runtime: String) async throws -> Int {
        guard let turnID else { throw GatewaySocket.Failure.missingExecutionGeneration }
        let deadline = ContinuousClock.now + .seconds(5)
        repeat {
            guard live?.turn.id == turnID, live?.isFinished == false, runtimeSessionID == runtime else {
                throw CancellationError()
            }
            if let generation = executionFence.generation(for: turnID) { return generation }
            try await Task.sleep(for: .milliseconds(100))
        } while ContinuousClock.now < deadline
        throw GatewaySocket.Failure.missingExecutionGeneration
    }

    /// Stop emptied Hermes's queue (`session.interrupt`): what the tray showed comes back to the top
    /// of Up Next, whole, held for a Send. Not at once: a turn Hermes started from its queue just
    /// before the Stop got there shows first and takes its envelope out of the tray
    /// (`takeExpectedFromGateway`); then, once the stopped turn settled, the stored chat says which
    /// of the rest ran after all (a row of their own turn) and which never did (`GatewayHeldQueue.
    /// purged(ranSince:)`). Only those come back, so nothing that ran is offered to run again.
    /// `baseline`: the newest stored message before the stopped turn.
    private func giveBackClearedByStop(baseline: Int?) {
        guard !gatewayHeld.isEmpty else { return }
        stopGiveBack?.cancel()
        stopGiveBack = Task { [weak self] in
            let deadline = Date.now.addingTimeInterval(15)
            while let self, self.isWorking || self.isFinishing, Date.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            try? await Task.sleep(for: .seconds(1))
            guard let self, !Task.isCancelled, !self.gatewayHeld.isEmpty else { return }
            var stored: [SessionMessage]?
            if let id = self.sessionID { stored = try? await self.fetchLatest(id).messages }
            guard !Task.isCancelled else { return }
            let cleared: [GatewayHeldQueue<QueuedFollowUp>.Entry]
            if let stored {
                // The person's messages since the stopped turn began, past that turn's own.
                let since = stored.filter { $0.role == "user" && ($0.id ?? 0) > (baseline ?? -1) }
                let ownIndex = since.firstIndex { !$0.isWaitingInQueue }
                cleared = self.gatewayHeld.purged(ranSince: ownIndex.map { Array(since[since.index(after: $0)...]) } ?? since)
            } else {
                // The chat couldn't be read: they come back held, for the person to decide.
                cleared = self.gatewayHeld.purged()
            }
            self.expectedFromGateway.removeAll { $0.kind == .fromQueue }
            let clearedTokens = cleared.compactMap(\.voiceRedirectToken)
            if !clearedTokens.isEmpty {
                self.markHeldTokensWithdrawn(clearedTokens)
            }
            guard !cleared.isEmpty else { return }
            ConnectionLog.logger.notice("chat: Stop cleared \(cleared.count) message(s) from the gateway's queue; back in Up Next")
            self.animateRows {
                self.queue.insert(contentsOf: cleared.map { entry in
                    var item = entry.item ?? QueuedFollowUp(text: entry.line)
                    item.isHeld = true
                    item.note = .clearedByStop
                    return item
                }, at: 0)
            }
        }
    }

    /// An attach found Hermes holding nothing this device had in the tray: it ran them while the
    /// app was away, or it let the chat go and dropped its queue (`docs/follow-ups.md` §4). The
    /// stored chat says which ran; the rest come back to the top of Up Next, whole, held for a
    /// Send (Maybe sent when Hermes still stores their waiting row, or the chat can't be read).
    private func giveBackDropped(_ dropped: GatewayHeldQueue<QueuedFollowUp>.Dropped) {
        // One give-back at a time and none lost: a later attach's waits for an earlier one's.
        let earlier = droppedGiveBack
        droppedGiveBack = Task { [weak self] in
            await earlier?.value
            guard let self, !Task.isCancelled else { return }
            var fetchedPage: SessionTranscript?
            if let id = self.sessionID { fetchedPage = try? await self.fetchLatest(id) }
            guard !Task.isCancelled else { return }
            let reconciled = dropped.reconcile(stored: fetchedPage?.messages)
            if !reconciled.promotedStoredTurns.isEmpty {
                if let page = fetchedPage, let id = self.sessionID, !self.isWorking, !self.isFinishing {
                    let missingTurn = reconciled.promotedStoredTurns.values.contains { turnID in
                        !self.items.contains { if case .assistant(let turn) = $0 { turn.id == turnID } else { false } }
                    }
                    if missingTurn {
                        let transcript = try? await self.latest(page, overKept: nil, id: id)
                        if let transcript, !Task.isCancelled, !self.isWorking, !self.isFinishing {
                            await self.applyLoaded(transcript)
                        }
                    }
                }
                for (token, turnID) in reconciled.promotedStoredTurns {
                    self.promotedHeldTurns[token] = turnID
                    self.withdrawnHeldTokens.remove(token)
                    self.dropDeferredRedirects(self.voiceTurnControl.withdrawHeldToken(token))
                }
            }
            if !reconciled.withdrawnTokens.isEmpty {
                self.markHeldTokensWithdrawn(reconciled.withdrawnTokens)
            }
            let given = reconciled.givenBack
            guard !given.isEmpty else { return }
            ConnectionLog.logger.notice("chat: the gateway dropped \(given.count) held message(s); back in Up Next")
            self.animateRows {
                self.queue.insert(contentsOf: given.map { back in
                    var item = back.entry.item ?? QueuedFollowUp(text: back.entry.line)
                    item.isHeld = true
                    item.note = back.maybeSent ? .mayHaveArrived : .droppedByGateway
                    return item
                }, at: 0)
            }
        }
    }

    private func respondInBotChat(to approval: ApprovalRequest, with choice: ApprovalChoice,
                                  landed: (@MainActor () -> Void)?, again: (@MainActor () -> Void)?,
                                  reported: (@MainActor (AnswerOutcome) -> Void)?) {
        guard let roster = gatewayRoster, let requestID = approval.gatewayRequestID else {
            // `docs/errors.md` §8.4 approve.noRoster: the card stays to be answered.
            showBanner(.answerNotSent(gateway: gatewayName))
            reported?(.failed)
            return
        }
        apply(.approvalResolved(requestID: approval.requestID))
        let result: JSONValue = .object(["choice": .string(choice.rawValue), "all": .bool(false)])
        sendAnswer(result, to: requestID, about: approval.summary, roster: roster, landed: landed, again: again, reported: reported)
    }

    /// Sends the person's answer to request `id` and keeps it until an attach shows Hermes has it
    /// (`AnswerLedger`): with no socket to send it on, it goes as soon as the chat is attached again,
    /// to that request only, if Hermes still waits for it.
    /// `landed` runs once the answer went out; `again` is the banner's Try Again when it didn't.
    /// `reported` hears what became of it, for a Needs You row that sent it.
    private func sendAnswer(_ result: JSONValue, to id: String, about summary: String, roster: BotRoster,
                            landed: (@MainActor () -> Void)? = nil, again: (@MainActor () -> Void)? = nil,
                            reported: (@MainActor (AnswerOutcome) -> Void)? = nil) {
        // Asked as a session event: answered in the same shape, never as a server request's response.
        if sessionPrompts.owns(id) {
            answerSessionPrompt(id, with: result, about: summary, roster: roster, landed: landed, again: again, reported: reported)
            return
        }
        answers.record(id: id, result: result, summary: summary)
        Task {
            // Hermes drops an answer to a request it no longer waits on without a word.
            guard await stillWaitsOn(id) else {
                answers.forget(id)
                if !markNotSent(id, .answeredElsewhere) {
                    addReceipt(String(localized: "Not sent · already answered on another device"), symbol: "info.circle")
                }
                reported?(.answeredElsewhere)
                return
            }
            let sent = await roster.respond(to: id, result: result)
            answers.finishSending(id, sent: sent)
            if sent {
                landed?()
                reported?(.landed)
            } else if answers.holds(id) {
                addQueuedReceipt(for: id)
                reported?(.queued)
            } else {
                reported?(.failed)
            }
        }
    }

    /// Answers a Hermes Agent 0.23 session prompt with `approval.respond` or `clarify.respond`, by
    /// its id and generation. Answered elsewhere or in an ended generation settles the card
    /// quietly; an answer Hermes refused or never got raises the card again to be answered.
    private func answerSessionPrompt(_ id: String, with result: JSONValue, about summary: String, roster: BotRoster,
                                     landed: (@MainActor () -> Void)?, again: (@MainActor () -> Void)?,
                                     reported: (@MainActor (AnswerOutcome) -> Void)?) {
        // A Bot's session is found by its profile; without it the answer comes back `not_found`.
        guard let runtime = runtimeSessionID,
              let call = sessionPrompts.answer(id, result: result, sessionID: runtime, profile: gatewayProfile) else {
            showBanner(.answerNotSent(gateway: gatewayName))
            reported?(.failed)
            return
        }
        Task {
            let outcome: SessionPromptOutcome
            var failure: (any Error)?
            do {
                outcome = SessionPrompts.outcome(result: try await roster.request(call.method, call.params))
            } catch {
                failure = error
                outcome = SessionPrompts.outcome(error: error)
            }
            let card = sessionPrompts.finish(call, outcome: outcome)
            if let card { raise(card) }
            switch outcome {
            case .resolved:
                landed?()
                reported?(.landed)
            case .answeredElsewhere:
                if !markNotSent(id, .answeredElsewhere) {
                    addReceipt(String(localized: "Not sent · already answered on another device"), symbol: "info.circle")
                }
                reported?(.answeredElsewhere)
            case .stoppedWaiting:
                if !markNotSent(id, .stoppedWaiting) {
                    addReceipt(String(localized: "Hermes stopped waiting before your answer got there · \(summary)"), symbol: "clock")
                }
                reported?(.stoppedWaiting)
            case .notWaiting:
                // The session is gone or moved on: the card stays down rather than asking again.
                if !markNotSent(id, .stoppedWaiting) {
                    addReceipt(String(localized: "Hermes isn't waiting on this answer any more · \(summary)"), symbol: "clock")
                }
                reported?(.stoppedWaiting)
            case .refused(let message):
                // Hermes's own words, with invisible characters shown, never red (`docs/chat.md` §4d).
                let shown = Problem.answerRefused(message)
                if card != nil, let again { showBanner(shown, retry: again) } else { showBanner(shown.withoutButtons) }
                reported?(.failed)
            case .notSent:
                // The real cause, not always the connection (`docs/errors.md` §8.4 approve.blamedConnection).
                let cause = failure.map { problem($0, .backend) } ?? .answerNotSent(gateway: gatewayName)
                let shown = Problem.answerFailed(cause)
                if card != nil, let again { showBanner(shown, retry: again) } else { showBanner(shown.withoutButtons) }
                reported?(.failed)
            }
        }
    }

    /// Hermes listed the requests still open on attaching (`open_requests`): answers it never got
    /// go again, by id, and answers that never went out to requests it stopped waiting for say so.
    private func settleAnswers(open: [String], roster: BotRoster) {
        let settled = answers.settle(openIDs: open)
        for entry in settled.resend {
            Task {
                let sent = await roster.respond(to: entry.id, result: entry.result)
                answers.finishSending(entry.id, sent: sent)
            }
        }
        for entry in settled.expired where !markNotSent(entry.id, .stoppedWaiting) {
            addReceipt(String(localized: "Hermes stopped waiting before your answer got there · \(entry.summary)"), symbol: "clock")
        }
    }

    /// The roster's socket dropped.
    func botChatConnectionLost() {
        // A message not taken yet says it's waiting, on its bubble. Not while the access gateway
        // wants a sign-in: the chat's banner says that, and no reconnect is coming until it's done
        // (`docs/connecting-and-voice.md` §11.10).
        if isWorking, delivery == nil, workspace?.accessRefusal == nil { connectionNote = String(localized: "Reconnecting…") }
    }

    /// The access gateway refused the roster's socket: it waits for the sign-in and says nothing
    /// of reconnecting meanwhile (`docs/connecting-and-voice.md` §11.10).
    func botChatWaitsForSignIn() {
        if connectionNote != nil { connectionNote = nil }
    }

    /// The roster's socket is back: re-attach and catch up on what was missed.
    /// Nothing running here and nothing waiting on the person.
    var isQuiet: Bool {
        !isWorking && !isFinishing && live == nil && pendingApproval == nil && requests.isEmpty && pendingUser == nil
            && queue.isEmpty && !helpers.hasLiveHelpers && !processTracker.processes.contains(where: \.isRunning)
    }

    /// The socket came back while this chat sat quiet and out of sight: it catches up when it's
    /// next opened (the ordinary open: fetch, then attach) rather than every chat ever opened
    /// resuming its session at once on a gateway that may only just have come back.
    func reconnectedOutOfSight() {
        guard !isBotChat, loadState == .loaded, sessionID != nil, isQuiet else {
            botChatReconnected()
            return
        }
        runtimeSessionID = nil
        loadState = .idle
    }

    func botChatReconnected() {
        // A Stop still waiting on its answer is let go: Stop shows again, and the re-attached
        // turn's events say how it ends (`stopBotTurn`).
        reconnectGeneration &+= 1
        isStopping = false
        if !gatewayHeld.isEmpty { gatewayQueueUncertain = true }
        // A send still on its way attaches the chat itself once the Bots are back (`runGatewayTurn`).
        guard !confirmingSend, delivery == nil else { return }
        switch loadState {
        case .idle:
            return // not opened yet
        case .loading, .failed:
            if !isWorking {
                // A load already under way carries on; starting it again would fetch twice. One
                // that ends with nothing to show asks again itself (`reloadBotChat`).
                if !isFetching { reload() }
                return
            }
        case .loaded:
            break
        }
        guard sessionID != nil else { return }
        // A second drop mid re-attach keeps the first runtime id: that's the one with our events.
        let previous = runtimeSessionID ?? replayRuntime
        replayRuntime = previous
        let cursor = replayCursor
        runtimeSessionID = nil
        // Hold live events until the missed ones have been replayed, then apply both in order.
        catchUpBuffer = []
        reattachTask?.cancel()
        reattachTask = Task {
            let running = await attachRetrying()
            guard !Task.isCancelled else { return }
            replayRuntime = nil
            var replay: EventReplay?
            if live != nil, let roster = gatewayRoster, let runtime = runtimeSessionID, runtime == previous,
               let result = await quietly("session.events.since", { try await eventsSince(cursor, runtime: runtime, on: roster) }) {
                replay = EventReplay(result, runtime: runtime, sentEpoch: cursor.epoch)
            }
            let held = catchUpBuffer ?? []
            catchUpBuffer = nil
            if connectionNote != nil { connectionNote = nil }
            guard live != nil else {
                // A transcript fetched moments ago (the socket connecting as the app starts) is
                // current: only a real outage needs catching up. Idle either way: Up Next goes, by
                // itself, unless that load is still attaching (it sends once it knows nothing runs).
                if let lastFetchedAt, Date.now.timeIntervalSince(lastFetchedAt) < 5 {
                    if !isFetching { drainQueueIfIdle(afterLoad: true) }
                    return
                }
                reload()
                return
            }
            applyCatchUp(replay, held: held)
            if running == true, !turnHasEnded, pendingAttachPromotion != nil {
                applyPendingAttachPromotionIfLive()
            }
            if running == nil, isWorking {
                // Half a minute of refusals: the turn's outcome is on the gateway. Sending the
                // message again could run it twice, so the card offers a reload, not a retry, and
                // the chat reloads by itself until it shows how the turn ended.
                failureIsRetryable = false
                fail(.reattach(cause: nil))
                settle()
                recoverSoon()
            } else if running == false {
                endAfterReattach()
            }
        }
    }

    /// Attached again after a drop, and Hermes says nothing runs on the chat
    /// (`TurnRecovery.afterReattach`). A turn on screen that hasn't heard its end by now never will:
    /// Hermes reaps a session 20 s after its socket left, and the new runtime replays nothing. It
    /// ends here and the stored chat says how (`recoverHeldTurn`). Not running yet is not over: a
    /// prompt Hermes hasn't taken (the send finds out what became of it) or a chat's agent still
    /// being built.
    private func endAfterReattach() {
        switch TurnRecovery.afterReattach(working: isWorking, promptTaken: turnGate.settles) {
        case .recover: settle()
        case .wait: break
        case .idle: drainQueueIfIdle() // what waited while offline goes now
        }
    }

    /// Applies a catch-up after an attach: the replay's events, then those that arrived while it
    /// was asked for, each once. A replay with a hole (or in another replay epoch than the chat
    /// knew) moves the cursor to the epoch Hermes answered in, so the held events still apply, and
    /// the turn takes what it missed from the stored chat (`takeStoredSteps`).
    private func applyCatchUp(_ replay: EventReplay?, held: [GatewayEvent]) {
        if let replay, replay.truncated { replayCursor.rejoin(after: replay) }
        for event in (replay?.events ?? []) + held { receive(event) }
        if let replay, replay.truncated { replayCursor.settle(after: replay) }
        takeStoredSteps(after: replay)
    }

    /// The socket's replay is in. One with a hole (`session.events.since` answered `truncated` or
    /// `snapshot_required`, or answered in a new replay epoch): Hermes no longer held every event
    /// the turn sent while the socket was down. The turn is marked for its stored rows as a run's
    /// `replay.truncated` marks it (`LiveTurn.note`), as `session.replay_gap` marks it
    /// (`LiveTurn.noteGap`), and the steps it took meanwhile are read from the stored chat now
    /// (Hermes stores as it goes): the live turn carries on from them, rather than without them
    /// until its end (`docs/chat.md` §2). Over the API server the steps have no call ids to pair
    /// them by, so its turn waits for its end.
    private func takeStoredSteps(after replay: EventReplay?) {
        if let replay { live?.note(replay) }
        guard let turnID = live?.turn.id, live?.needsReload == true, let sessionID else { return }
        let after = turnBaseline?.turnID == turnID ? turnBaseline?.newest : newestBeforeTurn
        storedStepsTask?.cancel()
        storedStepsTask = Task { [weak self] in
            guard let page = try? await self?.fetchLatest(sessionID), let self, !Task.isCancelled,
                  self.live?.turn.id == turnID else { return }
            self.live?.takeStored(from: page.messages, after: after)
            LoadTrace.mark(self.stableKey, "replay truncated: \(self.live?.needsReload == false ? "took the stored steps" : "nothing stored yet")")
        }
    }

    /// `session.resume`, retried while a turn is open. Right after a drop Hermes is often still
    /// settling the old connection ("session disconnect interrupt settling", "retry resume") while
    /// the turn keeps running, so one refusal says nothing about the turn. Idle chats attach again
    /// with their next message.
    private func attachRetrying() async -> Bool? {
        var delay = 0.5
        for attempt in 0..<8 {
            if attempt > 0 {
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 8)
            }
            guard !Task.isCancelled, gatewayRoster?.isConnected == true else { return nil }
            if let running = await attachGatewayChat() { return running }
            guard live != nil else { return nil }
        }
        return nil
    }

    /// A turn's outcome is on the gateway and this chat lost track of it: it reloads by itself, every
    /// few seconds while connected, until the transcript shows how the turn ended (the uncertain
    /// card clears then) and the chat is attached again (a turn still running streams on here), as
    /// Reload would. Stops after two minutes, or when something else attached it.
    private func recoverSoon() {
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            for attempt in 0..<20 {
                try? await Task.sleep(for: .seconds(attempt == 0 ? 2 : 6))
                guard !Task.isCancelled, let self else { return }
                guard self.turnError?.canRetry == false || self.runtimeSessionID == nil else { return }
                guard !self.isWorking, !self.isFinishing, self.gatewayRoster?.isConnected == true else { continue }
                self.reload()
                await self.loadTask?.value
            }
        }
    }

    /// A prompt sent over the socket, to find it again if its answer never came.
    /// A prompt sent over the socket, to find it again if its answer never came: by where and
    /// when it went in, never by its words (`LostPrompt`).
    struct SentPrompt {
        let at: Date
        /// The newest stored message the chat knew when it was sent.
        let knownNewestID: Int?
        /// The exact prompt string submitted over `prompt.submit`, used to match positive queued or
        /// running evidence in `session.resume` independently of `LostPrompt`'s 15 s clock window.
        let prompt: String
    }

    enum Arrival {
        /// Attached again, and a turn runs: this message's (it was the last thing sent).
        case running
        /// Stored, and nothing runs: its turn is over and the stored chat has the reply.
        case answered
        /// Stored, but the chat couldn't attach again to follow its turn.
        case unfollowed
        /// No sign of it, which proves nothing: Hermes may still take it (`LostPrompt`). Never
        /// sent again by itself; the person can, from the card.
        case unknown
    }

    /// Whether a failed send may still have reached Hermes: it went out and the answer was lost.
    /// Hermes refusing it, or no socket to send it on, is a clear no.
    nonisolated static func mayHaveArrived(_ error: any Error) -> Bool {
        if error is GatewayRPCError || error is FileRefusal || error is CancellationError { return false }
        if let failure = error as? GatewaySocket.Failure, failure == .notConnected { return false }
        return true
    }

    /// What became of a prompt whose answer never came: a turn running on the chat is its
    /// (it was the last thing sent); otherwise the stored chat has it or not. Not "not there"
    /// unless Hermes also says nothing runs: a busy gateway may not have stored it yet.
    private func arrival(of sent: SentPrompt) async -> Arrival {
        confirmingSend = true
        defer { confirmingSend = false }
        // Attached again, with what streamed meanwhile caught up first (as `botChatReconnected`).
        let previous = runtimeSessionID
        let cursor = replayCursor
        catchUpBuffer = []
        // Settled only by evidence, a turn Hermes took with or after it or a row it stored
        // (`LostPrompt`), looked for every 3 s for a minute and a half: Hermes can take a prompt
        // late (building the chat's agent it says idle; a starved Mac reads a dead socket's last
        // frames late), and a resend then ran the message twice. The socket usually died with the
        // answer, and the roster hears of it a moment after: each look waits for a live
        // connection, and a reply running streams on here.
        let key = LostPrompt(knownNewestID: sent.knownNewestID, sentAt: sent.at)
        let deadline = Date.now.addingTimeInterval(Self.lostAnswerPatience)
        var running: Bool?
        var finding = LostPrompt.Finding.nothingYet
        while !Task.isCancelled {
            while gatewayRoster?.isConnected != true, Date.now < deadline, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
            }
            // One attach per look: the looks themselves are the retries.
            if let attached = await attachGatewayChat() { running = attached }
            let positiveRunningMatch = VoiceHeldTurnCoordinator.hasPositiveRecoveredRunningMatch(
                running: running,
                submittedPrompt: sent.prompt,
                inflightUser: attachedInflightUser,
                queuedPrompts: attachedQueuedPrompts
            )
            var messages: [SessionMessage]?
            if !positiveRunningMatch, !key.wasTaken(running: running == true, turnStartedAt: attachedTurnStartedAt), let stored = sessionID {
                messages = (try? await fetchLatest(stored))?.messages
            }
            finding = key.finding(running: running == true, turnStartedAt: attachedTurnStartedAt, messages: messages)
            guard !positiveRunningMatch, finding == .nothingYet, Date.now < deadline, !Task.isCancelled else { break }
            try? await Task.sleep(for: .seconds(3))
        }
        var replay: EventReplay?
        if running == true, let roster = gatewayRoster, let runtime = runtimeSessionID, runtime == previous,
           let result = await quietly("session.events.since", { try await eventsSince(cursor, runtime: runtime, on: roster) }) {
            replay = EventReplay(result, runtime: runtime, sentEpoch: cursor.epoch)
        }
        let held = catchUpBuffer ?? []
        catchUpBuffer = nil
        applyCatchUp(replay, held: held)
        // Not attached on this socket: the next reload attaches (`botChatReconnected` stood aside).
        if running == nil { runtimeSessionID = nil }
        switch VoiceHeldTurnCoordinator.resolveLostReceiptArrival(
            finding: finding,
            running: running,
            submittedPrompt: sent.prompt,
            inflightUser: attachedInflightUser,
            queuedPrompts: attachedQueuedPrompts
        ) {
        case .running: return .running
        case .answered: return .answered
        case .unfollowed: return .unfollowed
        case .unknown: return .unknown
        }
    }

    /// How long a send whose answer was lost is looked for before the person is asked.
    static let lostAnswerPatience: TimeInterval = 90

    /// The roster changed: pick up messages that arrived while nothing streamed here
    /// (routine results, other Bots' messages, turns on another device).
    /// A notification for this chat was opened: the reply it announced is fetched now, not when
    /// the roster next notices the chat moved (after the socket is back and a busy Mac has
    /// answered `profiles.list`). Not there yet, it's looked for again a few times over about
    /// 20 s: Hermes notifies as a turn ends, and a busy Mac can store the reply after that.
    func notificationOpened(sentAt: Date?) {
        guard sessionID != nil || isBotChat else { return }
        notifiedCatchUp?.cancel()
        let held = rawMessages.last?.id
        notifiedCatchUp = Task { [weak self] in
            for wait in [0.0, 2, 3, 5, 10] {
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                guard let self, !Task.isCancelled else { return }
                // Here, or streaming in: nothing to look for.
                if self.live != nil || self.isWorking { return }
                if SessionTranscript.showsAnnouncedReply(self.rawMessages, sentAt: sentAt, heldNewest: held) { return }
                if !self.isFetching { self.reload() }
                await self.loadTask?.value
            }
        }
    }

    func botRosterChanged(_ bot: BotProfile, previous: BotProfile?) {
        // A turn shown here, even one whose reply is in, ends with its own fetch (`applyLoaded`).
        guard !isWorking, !isFinishing, live == nil else { return }
        // Still on its placeholder with no load under way and none waiting its turn
        // (`retriesQuietly`): the roster is here, so the chat can load.
        if loadState == .loading, !isFetching, quietRetry == nil {
            reload()
            return
        }
        guard loadState == .loaded else { return }
        // Shown from the device's copy while the first fetch is out (a launch): that fetch isn't
        // thrown away for the roster's news, it goes once more after (`fetchAgain`).
        func reloadAfterAnyFetch() {
            if isFetching { fetchAgain = true } else { reload() }
        }
        if sessionID == nil, bot.canonicalSession != nil {
            reloadAfterAnyFetch()
            return
        }
        // New messages can come without a newer activity time: Hermes' one-shot `hermes chat` (a
        // Bot's message delivered while no app held the chat) answers its own background process
        // without touching `last_activity_at`.
        let chat = bot.canonicalSession.map(BotChatMark.init)
        let chatMoved = chat != nil && seenChat != nil && chat != seenChat
        seenChat = chat
        guard let active = bot.activitySession?.lastActive else { return }
        if let seen = seenActivity, active <= seen.addingTimeInterval(0.5) {
            if chatMoved { reloadAfterAnyFetch() }
            return
        }
        seenActivity = active
        if chatMoved || bot.canonicalSession?.lastActive == active {
            reloadAfterAnyFetch()
        }
    }
}

extension HermesError {
    /// Bot Mode failures (socket, RPC and backend errors) as an app error.
    nonisolated static func botMode(_ error: any Error) -> HermesError {
        if let error = error as? HermesError { return error }
        return .server(status: 0, code: nil, message: BotRoster.describe(error))
    }
}

/// What the roster says about a Bot Chat's newest message, to notice turns that didn't stream here.
struct BotChatMark: Equatable {
    var count: Int?
    var preview: String?

    init(_ session: BotSessionRef) {
        count = session.messageCount
        preview = session.preview
    }
}

// MARK: - Archive and Start Fresh (docs/bots-groups-skills.md §1.5)

extension ConversationModel {
    /// The chat was archived on Hermes and a new one takes its place: this one lets go of its
    /// session and forgets what the device kept of it, so nothing brings the archived chat back.
    /// Up Next stays: the new chat takes it over with the draft (`pickUp(from:)`).
    func letGoForFreshStart() async {
        if let roster = gatewayRoster, let runtime = runtimeSessionID {
            if (try? await roster.sessionAuthority()) == true {
                if let subscription = attachedSubscriptionID {
                    _ = try? await roster.request("session.detach", SessionMutation.detachParams(
                        sessionID: runtime, subscriptionID: subscription, profile: gatewayProfile))
                }
            } else {
                _ = try? await CheckpointsClient { method, params in try await roster.request(method, params) }.closeSession(sessionID: runtime)
            }
        }
        runtimeSessionID = nil
        attachedSubscriptionID = nil
        cancelAll()
        if let stableKey {
            UserDefaults.standard.removeObject(forKey: "parts.\(stableKey)")
            UserDefaults.standard.removeObject(forKey: "goal.\(stableKey)")
        }
        keptTurn = KeptTurn()
        if let cacheKey { await TranscriptCache.removeNow(cacheKey) }
    }

    /// The new chat takes over from the archived one: what the person was writing, with its
    /// attachments, skills and quotes, a queued message being edited, and Up Next, paused if Stop
    /// had paused it. From here on the old chat sends nothing and leaves the kept queue alone.
    func pickUp(from old: ConversationModel) {
        old.hasLetGo = true
        openedSinceLaunch = openedSinceLaunch || old.openedSinceLaunch
        // A draft staged for the new chat while it opened stays, unless the person was writing.
        if old.hasDraftText || old.draftCommand != nil || !hasDraftText {
            draft = old.draft
            draftReferences = old.draftReferences
            draftCommand = old.draftCommand
        }
        attachments = old.attachments + attachments
        files = old.files + files
        skills = old.skills
        replyingTo = old.replyingTo
        stashedDraft = old.stashedDraft
        editingQueued = old.editingQueued
        let taken = FreshStart.upNext(from: old.queue, into: queue, removed: old.withdrawnQueuedIDs, isPaused: old.queuePaused)
        queue = taken.queue
        queuePaused = taken.isPaused
    }

    /// The archive is over, with a new chat or a refusal: what waited in Up Next meanwhile goes, in
    /// a chat that has already loaded. One still loading sends it once it has.
    func freshStartEnded() {
        if loadState == .loaded, !isFetching { drainQueueIfIdle(afterLoad: true) }
    }

    /// When this Bot's chat started fresh, for the divider at its top: only while the chat shows
    /// nothing from before then.
    var startedFreshAt: Date? {
        guard let botName, let date = roster?.freshStarts[botName] else { return nil }
        if let first = rawMessages.first?.timestamp, first < date.addingTimeInterval(-1) { return nil }
        return date
    }

    /// The reply failed in a way sending again repeats (a refused key, a policy, no credit): a
    /// Bot's chat offers to start fresh instead of Try Again.
    func startsFresh(after failure: TurnFailure) -> Bool {
        isBotChat && failure.provider == nil && failure.canRetry && !failure.mayResend
            && failure.problem.id == "run.failed" && failure.problem.actions.isEmpty
    }
}

/// A turn that ended badly, as shown under the transcript.
struct TurnFailure: Equatable {
    let message: String
    /// Whether sending the message again is safe (the failed run definitely stopped).
    let canRetry: Bool
    /// The row under the turn (`runFailedRow`, `docs/chat.md` §2).
    var problem: Problem
    /// The turn it's about: its own footer leaves the failure to the row.
    var turnID: String?
    /// The model provider's sign-in or key, or no provider at all (`docs/setup.md` §4.3).
    var provider: ProviderProblem?
    /// Hermes didn't confirm it got the message: the card offers Send Again, the person's choice
    /// (never automatic: it may still show up).
    var mayResend = false
}


// MARK: - Widgets (docs/widgets.md)

extension ConversationModel {
    /// The platform word an answer carries, so other devices can say where it was given.
    static var widgetDevice: String {
        #if os(macOS)
        "Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #endif
    }

    /// The chat's facts follow its rows and the message on its way (§5). Only on gateways with
    /// widgets, or with inline widgets on: nothing to scan anywhere else.
    fileprivate func refreshWidgetFacts() {
        let inline = WidgetSettings.rendersDeliveryBlocks(pluginPresent: workspace?.widgets.isAvailable == true)
        guard let widgets = workspace?.widgets, widgets.isAvailable || inline || !widgetFacts.shown.isEmpty else { return }
        var rows = items
        if let pendingUser { rows.append(.user(pendingUser)) }
        let facts = WidgetChatFacts.build(rows) { entry in
            // A routine's delivery the plugin processed carries its widgets inline (§2).
            guard inline, entry.routineName != nil else { return [] }
            return ReplySplitter.split(entry.text, inlineWidgets: true).compactMap { segment in
                guard case .inline(let json) = segment else { return nil }
                return widgets.ingest(json, fromText: true)?.id
            }
        }
        if facts != widgetFacts { widgetFacts = facts }
    }

    /// The Bot widget's reply line follows the Bot Chat's newest finished answer
    /// (`docs/bots-groups-skills.md` §1.1a). Rows change with every update, so it does nothing
    /// until a newer answer has finished, and only then reads the shared store.
    fileprivate func publishBotWidgetReply() {
        #if os(iOS)
        guard let botName, !isOtherBotChat, let roster else { return }
        guard let turn = items.lastAssistantAnswer, let at = turn.finishedAt,
              at != widgetReplyMark else { return }
        widgetReplyMark = at
        guard let target = BotWidget.Target(gatewayID: roster.botID, profile: botName) else { return }
        let shared = PushShared.current
        guard BotWidgetDirectoryStore(defaults: shared.defaults).read().bot(target) != nil else { return }
        let showDetails = shared.preferences.showDetails
        let store = BotWidgetReplyStore(defaults: shared.defaults)
        let before = store.read(target: target, showDetails: showDetails)
        store.write(turn.answer, at: at, target: target, writer: .app, showDetails: showDetails)
        if before != store.read(target: target, showDetails: showDetails) {
            Task { await BotWidgetReload.matching(target) }
        }
        #endif
    }

    /// How this chat's widgets reach the store and send their answers; one per chat.
    var widgetHost: WidgetHost? {
        guard let widgets = workspace?.widgets else { return nil }
        if let widgetHostStorage { return widgetHostStorage }
        let host = WidgetHost(conversation: self, store: widgets)
        widgetHostStorage = host
        return host
    }

    /// A message can go now, or wait for the gateway.
    var canSendWidgetAnswer: Bool { isReachable }

    /// Why a widget's answer can't go now (`docs/errors.md` §13.3 `widget.cantSend`): what keeps
    /// Bot Mode or the gateway down, never "you're offline" for every reason.
    var widgetNotSentLine: String {
        let overBotMode = isBotChat || usesGateway
        let context = workspace.map { Problem.Context($0.bot.baseURL, name: $0.bot.name, device: VoiceSetup.deviceKind) } ?? Problem.Context()
        if overBotMode {
            return Problem.widgetNotSent(gatewayRoster?.state.problem, botMode: true, in: context)
        }
        if case .failed(let error)? = workspace?.connection, let workspace {
            return Problem.widgetNotSent(Problem.of(error, in: workspace.problemContext(for: error)), botMode: false, in: context)
        }
        return Problem.widgetNotSent(nil, botMode: false, in: context)
    }

    /// Sends a widget's answer as Send Next, whatever the follow-up setting, and never through the
    /// composer: the draft stays as it was (§5). Offline it isn't sent at all (batches wait in the
    /// store instead).
    func sendWidgetAnswer(_ answer: WidgetAnswer) {
        var answer = answer
        if answer.device == nil { answer.device = Self.widgetDevice }
        guard isReachable else {
            workspace?.widgets.noteNotSent(answer, line: widgetNotSentLine)
            return
        }
        sendWidgetMessage(answer.message, answer: answer)
    }

    /// Try Again: the same message, mid and all, so the agent's `claim` answers it once.
    func resendWidgetAnswer(_ text: String) {
        guard let answer = WidgetAnswer.parse(text) else { return }
        guard isReachable else {
            workspace?.widgets.noteNotSent(answer, line: widgetNotSentLine)
            return
        }
        sendWidgetMessage(text, answer: answer)
    }

    private func sendWidgetMessage(_ text: String, answer: WidgetAnswer) {
        if isWorking || isFinishing || isBotTurnOpen || waitsForChat || holdsForFreshStart {
            // Behind the running turn: it never steers or redirects it.
            workspace?.widgets.noteSent(answer, queued: true)
            waitInUpNext(QueuedFollowUp(text: text))
        } else {
            workspace?.widgets.noteSent(answer, queued: false)
            start(text: text, images: [], files: [])
        }
    }

    /// A suggestion's words, sent as the person's own message (§7).
    func sendSuggestion(_ words: String) {
        guard isReachable, !isWorking, !isFinishing, !isBotTurnOpen else { return }
        start(text: words, images: [], files: [])
    }

    /// The widget tool's own steps never show: its run events are read here instead (§2).
    fileprivate func widgetToolEvent(_ event: TurnEvent) -> Bool {
        switch event {
        case .toolStarted(_, let name, _, _), .toolDetails(_, let name, _, _), .toolArguments(_, let name, _):
            return WidgetToolResult.toolNames.contains(name)
        case .toolFinished(_, let name, _, _, _, _):
            guard WidgetToolResult.toolNames.contains(name) else { return false }
            // A run's event carries only a preview; Hermes stored the row before saying so.
            if name == WidgetToolResult.widgetTool, !usesGateway { Task { await fetchWidgetRows() } }
            return true
        default:
            return false
        }
    }

    /// The socket's `tool.complete` carries the parsed result, when tool progress is on; without
    /// it, the stored row has it.
    fileprivate func receiveWidgetResult(_ result: JSONValue?) {
        if let result, let json = WidgetToolResult.payload(from: result) {
            workspace?.widgets.ingest(json)
        } else {
            Task { await fetchWidgetRows() }
        }
    }

    /// Reads the chat's newest rows again for widget payloads, with the ones compression set aside.
    /// Returns why the rows didn't read, for a widget that's still missing to say
    /// (`docs/errors.md` §13.3 `widget.missing`); the other callers only refresh.
    @discardableResult
    func fetchWidgetRows(limit: Int = 30) async -> (any Error)? {
        guard let sessionID else { return nil }
        let page: SessionTranscript
        do {
            if botName == nil, let client = workspace?.client, !usesGateway {
                page = try await client.transcript(sessionID: sessionID, limit: limit, offset: 0, includeCompacted: true)
            } else {
                page = try await fetchPage(sessionID, limit: limit, offset: 0)
            }
        } catch {
            return error
        }
        workspace?.widgets.ingest(messages: page.messages)
        return nil
    }

    /// Tells the plugin this chat is the app's, before its first prompt: Hermes builds a chat's
    /// system prompt once, and only the app's chats keep their directives (§11). A Bot Chat asks its
    /// own Bot's profile, which can have the plugin when Hermes itself doesn't, and the other way round.
    fileprivate func markForWidgets(runtime: String, roster: BotRoster) async {
        guard let widgets = workspace?.widgets, widgets.reaches(profile: gatewayProfile), let stored = sessionID,
              widgets.needsMark(stored) else { return }
        // The agent runs under the stored id; the plugin marks every id it's given (§11).
        let client = AppWidgetsClient(profile: gatewayProfile) { method, params in try await roster.request(method, params) }
        guard (try? await client.markSession(runtimeID: runtime, storedID: stored)) != nil else { return }
        widgets.noteMarked(stored)
        // Where only a Bot has the plugin, its open chat is the way in for the rest (`pluginClient`).
        widgets.markKnownChats()
        await widgets.registerKeyIfNeeded()
    }

    /// Tells the plugin which app sends this turn, just before its `prompt.submit`, with `text`
    /// exactly as the submit sends it: after skills are expanded and attachments joined (§11).
    fileprivate func announceClient(runtime: String, text: String, roster: BotRoster) async {
        guard let widgets = workspace?.widgets, let stored = sessionID else { return }
        await widgets.announceClient(runtime: runtime, storedID: stored, text: text, profile: gatewayProfile) { method, params in
            try await roster.request(method, params)
        }
    }
}

private extension Array where Element == TranscriptItem {
    /// The newest assistant turn that finished with an answer.
    var lastAssistantAnswer: AssistantTurn? {
        for item in reversed() {
            if case .assistant(let turn) = item, case .complete = turn.state,
               !turn.answer.isEmpty, turn.finishedAt != nil {
                return turn
            }
        }
        return nil
    }
}
