import Foundation
import HermesKit
#if os(macOS)
import AppKit
#endif

/// What each of a gateway's chats is doing right now (`docs/inbox.md` §2 The activity line): one
/// line per chat, for the rows, the jump pill and the Live Activity.
///
/// Chats the app is attached to (open, or recently opened and still subscribed) say exactly what
/// runs: the tool, the helpers, the words, what Hermes waits for. The others come from
/// `session.active_list` (Bot Mode), polled every 5 s while a list is on screen and after
/// `sessions.changed`. A gateway without Bot Mode has its list polled while it's on screen. A Mac
/// app behind other apps asks every 30 s and not on each change: its list stays on screen all day,
/// and the dashboard it asks is often the busy process on that Mac.
@Observable
final class LiveActivity {
    /// The line per chat key (as `UnreadStore`'s), only for chats with something to say. Rows
    /// never read it: each follows its own chat's `ActivitySlot`.
    private(set) var lines: [String: ActivityLine] = [:] {
        didSet {
            shown = lines
            for key in Set(oldValue.keys).union(lines.keys) where oldValue[key] != lines[key] {
                slots[key]?.show(lines[key])
            }
            #if HERMES_PUSH
            // In front, the badge counts the chats whose row waits on the person (`docs/notifications.md` §2 Badge).
            if Set(lines.filter { $0.value.needsYou }.keys) != Set(oldValue.filter { $0.value.needsYou }.keys) {
                Task { await PushCenter.shared.applyBadge() }
            }
            #endif
        }
    }
    /// Each listed chat's own slot (`slot(for:)`): a row follows its own chat, not every chat's
    /// line, which changes up to four times a second while one of them writes.
    @ObservationIgnored private var slots = RowSlots<String, ActivitySlot>()
    /// `lines`, read without following it: a new slot starts from it.
    @ObservationIgnored private var shown: [String: ActivityLine] = [:]
    /// Bots whose reply just landed: their face is happy for 2 s (`docs/bot-faces.md` §9).
    @ObservationIgnored private var justReplied: Set<String> = []

    @ObservationIgnored weak var workspace: BotWorkspace?
    @ObservationIgnored private var trackers: [String: ActivityTracker] = [:]
    @ObservationIgnored private var remote: [String: ActivityLine] = [:]
    /// The last turn stopped (an attached chat's error, or a `failed_turn` row), until opened.
    @ObservationIgnored private var failures: [String: String] = [:]
    @ObservationIgnored private var visibleLists = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var pollBackoff = IdlePollBackoff()
    @ObservationIgnored private var awaitingSoonPoll = false
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    /// Which version of each attached chat's rows its last line was read from (`refresh`).
    @ObservationIgnored private var lastLineVersions: [String: Int] = [:]
    @ObservationIgnored private var lineRefresh: Task<Void, Never>?
    @ObservationIgnored private var pollSoon: Task<Void, Never>?
    @ObservationIgnored private var lastListRefresh = Date.distantPast
    #if os(macOS)
    @ObservationIgnored private var activationObserver: (any NSObjectProtocol)?
    #endif

    init() {
        #if os(macOS)
        // Back in front: the lines as they are now, not at the next 30 s look.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.pollTask != nil else { return }
                self.startPolling()
            }
        }
        #endif
    }

    // MARK: Reading

    /// A chat's slot, made the first time it's asked for. Making one reads no other chat's line,
    /// so a row that comes on screen doesn't follow every chat's.
    func slot(for key: String) -> ActivitySlot {
        slots.slot(for: key) {
            let slot = ActivitySlot()
            slot.show(shown[key])
            slot.justReplied = key.hasPrefix("bot:") && justReplied.contains(String(key.dropFirst(4)))
            return slot
        }
    }

    /// A chat's line, words being written included: only what shows the words reads it.
    func line(for key: String) -> ActivityLine? {
        slot(for: key).line
    }

    /// A chat's line without the words being written (`ActivityLine.fadeKey`): whether it runs,
    /// what it does and whether it needs the person, which a streaming reply doesn't change.
    func state(for key: String) -> ActivityLine? {
        slot(for: key).state
    }

    /// A chat's line as it is now, followed by nothing: for the model's own checks, never a view.
    func current(_ key: String) -> ActivityLine? {
        shown[key]
    }

    /// How many slots there are, for `UnreadStore`'s pruning.
    var slotCount: Int { slots.count }

    /// Chats that left the lists take their slots along, unless they still have something to
    /// say. `keeping` holds every key a row or a screen may still read.
    func prune(keeping keys: Set<String>) {
        slots.prune(keeping: keys) { _, slot in slot.line != nil }
    }

    // MARK: Lists on screen

    /// A chat list came on screen: poll while it's there.
    func listAppeared() {
        visibleLists += 1
        let wasBackedOff = pollBackoff.idleStreak > 0
        pollBackoff.reset()
        guard pollTask == nil || wasBackedOff else { return }
        startPolling()
    }

    func listDisappeared() {
        visibleLists = max(0, visibleLists - 1)
        guard visibleLists == 0 else { return }
        awaitingSoonPoll = false
        pollTask?.cancel()
        pollTask = nil
    }

    /// Now (or after `initialDelay`), then 5 s while active, backing off exponentially when idle
    /// (`5 s -> 15 s -> 30 s -> 60 s`; at least 30 s while the Mac app is in the back).
    private func startPolling(initialDelay: Double = 0, resetBackoff: Bool = true) {
        guard visibleLists > 0 else { return }
        if resetBackoff { pollBackoff.reset() }
        pollSoon?.cancel()
        pollSoon = nil
        pollTask?.cancel()
        awaitingSoonPoll = initialDelay > 0 && initialDelay <= 1
        pollTask = Task { [weak self] in
            if initialDelay > 0 {
                let tolerance = initialDelay <= 1 ? 0 : initialDelay * 0.2
                try? await Task.sleep(for: .seconds(initialDelay), tolerance: .seconds(tolerance))
                guard !Task.isCancelled else { return }
            }
            self?.awaitingSoonPoll = false
            while let self, !Task.isCancelled {
                let active = await self.poll()
                guard !Task.isCancelled else { return }
                self.pollBackoff.record(active: active)
                let interval = self.pollBackoff.interval(inBack: AppPresence.isInBack)
                try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval * 0.2))
            }
        }
    }

    /// `sessions.changed`: a turn started or ended somewhere.
    func sessionsChanged() {
        guard let delay = pollBackoff.rearmDelayForEvent(inBack: AppPresence.isInBack) else { return }
        if visibleLists > 0 {
            // Wake any long idle sleep and fold the 0.5 s poll into the single poll loop so joined
            // polls are never double-counted.
            guard !awaitingSoonPoll else { return }
            startPolling(initialDelay: delay, resetBackoff: false)
            return
        }
        guard pollSoon == nil else { return }
        pollSoon = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled else { return }
            self.pollSoon = nil
            let active = await self.poll()
            self.pollBackoff.record(active: active)
        }
    }

    func tearDown() {
        awaitingSoonPoll = false
        pollTask?.cancel()
        tickTask?.cancel()
        pollSoon?.cancel()
        lineRefresh?.cancel()
        pollTask = nil
        tickTask = nil
        pollSoon = nil
        lineRefresh = nil
        #if os(macOS)
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        #endif
    }

    @discardableResult
    private func poll() async -> Bool {
        guard let workspace else { return false }
        if workspace.projects?.client != nil, workspace.roster?.isConnected == true {
            guard let active = await workspace.projects.activeSessions() else { return false }
            var seen: Set<String> = []
            var next: [String: ActivityLine] = [:]
            for row in active {
                let key = workspace.unreadKey(forStoredSession: row.sessionKey)
                seen.insert(key)
                var tracker = trackers[key] ?? ActivityTracker()
                tracker.update(status: row.status, preview: row.preview)
                trackers[key] = tracker
                if let line = tracker.line { next[key] = line }
            }
            trackers = trackers.filter { seen.contains($0.key) }
            let changed = next != remote
            if changed {
                remote = next
                refresh()
            }
            let hasWorkingAttached = workspace.attachedConversations.contains { $0.1.isWorking }
            return IdlePollBackoff.isPollActive(
                sessions: active,
                hasLiveLines: !next.isEmpty,
                linesChanged: changed,
                hasWorkingAttached: hasWorkingAttached
            )
        } else if visibleLists > 0, Date.now.timeIntervalSince(lastListRefresh) >= 15 {
            // No change events without Bot Mode: the list itself, now and then.
            lastListRefresh = .now
            await workspace.refreshSessions()
            return workspace.attachedConversations.contains { $0.1.isWorking }
        }
        return false
    }

    // MARK: Attached chats

    /// An attached chat started, changed or finished a turn: follow it at most 4 times a second
    /// while it works (`docs/inbox.md` §3).
    func conversationChanged() {
        let busy = refresh()
        if busy {
            let wasBackedOff = pollBackoff.idleStreak > 0
            pollBackoff.reset()
            if wasBackedOff, visibleLists > 0, !AppPresence.isInBack, !awaitingSoonPoll {
                startPolling(initialDelay: pollBackoff.interval(inBack: false), resetBackoff: false)
            }
        }
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                let busy = self.refresh()
                if !busy {
                    self.tickTask = nil
                    return
                }
            }
        }
    }

    /// An idle attached chat's last line moved: a reply stored, a message sent, a turn that ended.
    /// Once for everything that moved in the same pass (a reload sets the rows and the turn).
    func lastLineMoved() {
        guard lineRefresh == nil else { return }
        lineRefresh = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.lineRefresh = nil
            self.refresh()
        }
    }

    /// The roster found a Bot answering another Bot where no events reach the app, or that turn
    /// ended (`BotRoster.runningElsewhere`).
    func elsewhereChanged() {
        refresh()
    }

    /// A Bot's turn settled (`BotRoster.chatSettledTurn`, `settleOwnTurn`): the line the last
    /// `session.active_list` gave its Bot Chat goes now, not at the next poll (30 s with the Mac app in
    /// the back). A poll that still lists it running brings it back.
    func botTurnSettled(_ name: String) {
        let key = UnreadStore.botKey(name)
        guard remote[key] != nil else { return }
        remote[key] = nil
        trackers[key] = nil
        refresh()
    }

    /// A reply landed in a Bot Chat: its face is happy for 2 s.
    func botReplied(_ name: String) {
        justReplied.insert(name)
        slots[UnreadStore.botKey(name)]?.justReplied = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.justReplied.remove(name)
            self.slots[UnreadStore.botKey(name)]?.justReplied = false
        }
    }

    /// The last turn of a chat counted in the list (`UnreadStore`): a `failed_turn` row, its text in
    /// `failed`, says it stopped.
    func lastTurn(of key: String, failed: String?) {
        guard failures[key] != failed else { return }
        failures[key] = failed
        refresh()
    }

    /// The chat was opened: a failure has been seen.
    func opened(_ key: String) {
        guard failures[key] != nil else { return }
        failures[key] = nil
        refresh()
    }

    /// Every line again. Returns whether an attached chat is still working.
    @discardableResult
    private func refresh() -> Bool {
        guard let workspace else { return false }
        var next = remote
        var busy = false
        for (key, message) in failures where next[key] == nil {
            next[key] = .failed(message)
        }
        let attached = workspace.attachedConversations
        let attachedKeys = Set(attached.map(\.0))
        lastLineVersions = lastLineVersions.filter { attachedKeys.contains($0.key) }
        for (key, conversation) in attached {
            // Four times a second while any chat works: an idle chat's last line only when what
            // it's read from moved, not flattened again from its last reply every time. The reply
            // that just ended counts before Hermes stores it (`rowLastLine`).
            if !conversation.isWorking, conversation.loadState == .loaded, lastLineVersions[key] != conversation.lastLineVersion {
                lastLineVersions[key] = conversation.lastLineVersion
                let (line, asOf) = conversation.rowLastLine
                workspace.unread.noteLastLine(key, line, asOf: asOf)
            }
            if let line = Self.line(for: conversation) {
                next[key] = line
                if conversation.isWorking { busy = true }
            } else if remote[key] != nil, !conversation.isWorking, conversation.loadState == .loaded {
                // Here it finished; the gateway's list may lag behind by a poll.
                next[key] = nil
            }
        }
        // A Bot answering another Bot in Hermes's one-shot process: no events, no `active_list`
        // row, only its stored rows (`ElsewhereTurn`). Its call when one is open, else thinking.
        for (name, turn) in workspace.roster?.runningElsewhere ?? [:] {
            let key = UnreadStore.botKey(name)
            guard next[key] == nil else { continue }
            if let tool = turn.runningTool {
                let descriptor = ToolDescriptor.describe(tool)
                next[key] = .tool(symbol: descriptor.symbol, title: descriptor.activeTitle, progress: nil)
            } else {
                next[key] = .thinking
            }
        }
        if next != lines {
            // A chat that stops running is counted now: `UnreadStore` waits out a running turn.
            let stopped = lines.contains { key, line in line.isLive && next[key]?.isLive != true }
            let liveBotsMoved = Set(lines.filter { $0.key.hasPrefix("bot:") && $0.value.isLive }.keys)
                != Set(next.filter { $0.key.hasPrefix("bot:") && $0.value.isLive }.keys)
            lines = next
            if stopped { workspace.unread.update() }
            // A Bot row stands at its activity while its turn runs (`RowTime`).
            if liveBotsMoved { workspace.roster?.reorder() }
        }
        return busy
    }

    /// An attached chat's line: what it waits for, else the tool, the helpers, the words.
    static func line(for conversation: ConversationModel) -> ActivityLine? {
        if let waiting = waitingLine(for: conversation) { return waiting }
        if !conversation.isWorking {
            return conversation.turnError.map { .failed($0.message) }
        }
        // The message hasn't reached the gateway: never "Thinking…" while it waits for it.
        if conversation.deliveryNote == .waiting { return .sending(gateway: conversation.gatewayName) }
        guard let live = conversation.live else { return .thinking }
        let progress = live.turn.plan.isEmpty ? nil : ActivityLine.PlanProgress(
            done: live.turn.plan.filter { $0.status == .completed }.count, total: live.turn.plan.count
        )
        if case .tool(let tool)? = live.turn.steps.last(where: { if case .tool(let tool) = $0 { tool.status == .running } else { false } }) {
            let descriptor = ToolDescriptor.describe(tool.name)
            return .tool(symbol: descriptor.symbol, title: toolTitle(descriptor, preview: tool.preview), progress: progress)
        }
        let helpers = conversation.helpers.tracker.orderedTeams.reduce(0) { $0 + $1.runningCount }
        if helpers > 0 { return .helpers(helpers) }
        let words = live.pendingText.isEmpty ? live.turn.answer : live.pendingText
        if !words.isEmpty { return .writing(ActivityLine.writingTail(words)) }
        return .thinking
    }

    /// What an attached chat waits for from the person: an approval, then its oldest request. The
    /// head of `line(for:)`, read alone by the Bot Chat's title, which mustn't redraw with each
    /// streamed word (`docs/chat.md` §4a).
    static func waitingLine(for conversation: ConversationModel) -> ActivityLine? {
        if conversation.pendingApproval != nil { return .waiting(.approval) }
        if let request = conversation.requests.first { return .waiting(needs(request)) }
        return nil
    }

    /// "Running swift test": a command says what it runs, other tools what they do.
    private static func toolTitle(_ descriptor: ToolDescriptor, preview: String?) -> String {
        guard descriptor.symbol == "terminal", let preview, !preview.isEmpty else { return descriptor.activeTitle }
        let words = preview.split(separator: " ").prefix(3).joined(separator: " ")
        return String(localized: "Running \(words)")
    }

    private static func needs(_ request: HermesRequest) -> ActivityLine.NeedsYou {
        switch request.kind {
        case .clarify, .choose: .question
        case .secret, .sudo, .vaultUnlock, .vaultSaveLogin, .vaultCode, .connection: .key
        }
    }
}

/// One chat's activity, observed alone (`LiveActivity.slot(for:)`). Its line changes up to four
/// times a second while the chat writes; its state only when the chat starts, stops, changes
/// tool or needs the person, so a row's face, rail and badge don't redraw with each word.
@Observable
final class ActivitySlot {
    /// The line, words being written included.
    fileprivate(set) var line: ActivityLine?
    /// The line without the words (`ActivityLine.fadeKey`).
    fileprivate(set) var state: ActivityLine?
    /// A Bot's reply just landed: its face is happy for 2 s (`docs/bot-faces.md` §9).
    fileprivate(set) var justReplied = false

    fileprivate func show(_ next: ActivityLine?) {
        if line != next { line = next }
        let nextState = next?.fadeKey
        if state != nextState { state = nextState }
    }
}
