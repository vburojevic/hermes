import Foundation
import HermesKit
import Observation
import os
import SwiftUI

/// A Bot's Board cards in its Bot Chat (`docs/bots-groups-skills.md` §1.4): every board's cards
/// assigned to the Bot's profile, read again every 30 s while the chat is on screen, and Mark Done.
/// Card titles are never logged.
@MainActor
@Observable
final class BotCardsModel {
    enum Phase: Equatable {
        /// No Bot Mode, no Board on the gateway, or no board: nothing shows.
        case absent
        /// The first read is under way.
        case loading
        case ready
        /// The first read found no board it could read.
        case failed
    }

    /// The chat Open Chat opens: the run's own chat, or the one the card came from.
    enum ChatLink: Equatable {
        case worker(String)
        case origin(String)
    }

    struct Refusal: Equatable {
        var words: String
        /// The card's column when it was refused: the words leave once the card moves.
        var column: String
    }

    let profile: String
    @ObservationIgnored private weak var workspace: BotWorkspace?
    private static let log = Logger(subsystem: "co.caffeinatedcode.hermes", category: "bot-cards")
    /// How often the cards are read again while the chat is on screen.
    static let refreshInterval: Duration = .seconds(30)

    private(set) var phase: Phase = .absent
    private(set) var strip: BotTaskStrip
    /// Boards that haven't answered the first read yet.
    private(set) var pendingBoards = 0
    /// Boards the first read couldn't read, by name, while the others' cards show.
    private(set) var failedBoards: [String] = []
    /// Why the cards couldn't be read (`docs/errors.md` §14.5 `board.load`): the pill and the
    /// failed lines stay short and carry it in their help and Copy Details. Keyed by board name,
    /// with `nil` for a read that failed before any board answered.
    private(set) var loadProblems: [String?: Problem] = [:]
    /// The first read has gone 0.5 s with no board answering: the skeleton shows.
    private(set) var showsSkeleton = false
    /// Cards being marked done, by strip id: they read "Done · now" and stay in place.
    private(set) var saving: Set<String> = []
    private(set) var refusals: [String: Refusal] = [:]
    /// The chat each card's Open Chat opens, looked up when the list opens.
    private(set) var chats: [String: ChatLink] = [:]
    /// The clock the badges read.
    private(set) var now = Date.now
    private(set) var isOpen = false
    var showsAll = false

    @ObservationIgnored private var order: [String] = []
    @ObservationIgnored private var sources: [String: BotTaskStrip.Source] = [:]
    @ObservationIgnored private var failedSlugs: Set<String> = []
    @ObservationIgnored private var workflow: BoardWorkflow?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var viewers = 0
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var skeletonTask: Task<Void, Never>?
    @ObservationIgnored private var stopTask: Task<Void, Never>?
    @ObservationIgnored private var chatsTask: Task<Void, Never>?
    @ObservationIgnored private var lookedUp: Set<String> = []

    init(workspace: BotWorkspace, profile: String) {
        self.workspace = workspace
        self.profile = profile
        strip = BotTaskStrip(profile: profile, sources: [])
    }

    private var client: BackendClient? {
        guard let roster = workspace?.roster, roster.isConnected else { return nil }
        return roster.boardClient
    }

    var isOnline: Bool { workspace?.roster?.isConnected == true }

    /// Whether the chat shows the line at all (§1.4 "When it's absent").
    var isShown: Bool {
        guard isOnline else { return false }
        switch phase {
        case .absent: return false
        case .loading: return showsSkeleton || !strip.isEmpty
        case .failed: return true
        case .ready: return !strip.isEmpty
        }
    }

    /// The first read's skeleton, before any card is known.
    var isLoadingLine: Bool { phase == .loading && strip.isEmpty }

    /// Some boards still loading under the cards that came.
    var isLoadingMore: Bool { phase == .loading && pendingBoards > 0 && !strip.isEmpty }

    func card(_ id: String) -> BotTaskStrip.Card? { strip.card(id) }

    // MARK: Lifetime

    /// A Bot Chat showing this Bot appeared: read the cards and keep them current.
    func appear() {
        viewers += 1
        stopTask?.cancel()
        stopTask = nil
        start()
    }

    /// The last Bot Chat for this Bot went away: stop reading shortly after (switching chats
    /// on the Mac disappears one before the next appears).
    func disappear() {
        viewers = max(0, viewers - 1)
        guard viewers == 0 else { return }
        stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, self.viewers == 0 else { return }
            self.stop()
            self.setOpen(false)
        }
    }

    /// The gateway connected or disconnected: read again at once when it's back.
    func connectionChanged() {
        guard viewers > 0 else { return }
        stop()
        if isOnline { start() } else { setOpen(false) }
    }

    func tearDown() {
        stop()
        stopTask?.cancel()
        stopTask = nil
        chatsTask?.cancel()
        chatsTask = nil
    }

    private func start() {
        guard pollTask == nil else { return }
        if !hasLoaded, isOnline {
            phase = .loading
            skeletonTask?.cancel()
            skeletonTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, self.phase == .loading else { return }
                self.showsSkeleton = true
            }
        }
        pollTask = Task { [weak self] in
            await self?.load()
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.refreshInterval, tolerance: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                // Not for a Mac app behind other apps: nobody is reading the chat.
                if !AppPresence.isInBack { await self.load() }
            }
        }
    }

    private func stop() {
        pollTask?.cancel()
        pollTask = nil
        skeletonTask?.cancel()
        skeletonTask = nil
        if phase == .loading { phase = hasLoaded ? .ready : .absent }
    }

    /// Why no cards could be read at all: the one read that failed, or the first board's.
    var loadProblem: Problem? {
        loadProblems[nil] ?? failedBoards.lazy.compactMap { self.loadProblems[$0] }.first
    }

    /// Try Again, after the cards couldn't be read.
    func retry() {
        hasLoaded = false
        failedSlugs = []
        failedBoards = []
        loadProblems = [:]
        stop()
        start()
    }

    // MARK: Reading

    private func load() async {
        guard let client else { return }
        let first = !hasLoaded
        do {
            async let workflowCall = client.boardWorkflow()
            let boards = try await client.boards()
            let workflow = try await workflowCall
            self.workflow = workflow
            order = boards.map(\.slug)
            sources = sources.filter { order.contains($0.key) }
            if first { pendingBoards = boards.count }
            var errors: [String: any Error] = [:]
            await withTaskGroup(of: (BoardInfo, Result<BoardSnapshot, any Error>).self) { group in
                for board in boards {
                    group.addTask {
                        // Built first and returned once: at -O, Swift 6.4 drops the first element of a
                        // tuple returned both in a `do` that awaits and in its `catch` (swiftlang/swift#92698).
                        let result: Result<BoardSnapshot, any Error>
                        do { result = .success(try await client.board(board.slug)) } catch { result = .failure(error) }
                        return (board, result)
                    }
                }
                for await (board, result) in group {
                    let snapshot = try? result.get()
                    if case .failure(let error) = result { errors[board.slug] = error }
                    if let snapshot {
                        let extras = sources[board.slug]?.extras ?? [:]
                        sources[board.slug] = BotTaskStrip.Source(board: board, snapshot: snapshot, workflow: workflow, extras: extras)
                        failedSlugs.remove(board.slug)
                    } else if sources[board.slug] == nil {
                        // A later read that fails keeps the last cards and says nothing.
                        failedSlugs.insert(board.slug)
                    }
                    if first { pendingBoards = max(0, pendingBoards - 1) }
                    now = .now
                    rebuild()
                }
            }
            failedBoards = order.filter { failedSlugs.contains($0) }.map { slug in
                boards.first { $0.slug == slug }.flatMap(\.name) ?? slug
            }
            var problems: [String?: Problem] = [:]
            if let workspace {
                for slug in order where failedSlugs.contains(slug) {
                    guard let error = errors[slug] else { continue }
                    let name = boards.first { $0.slug == slug }.flatMap(\.name) ?? slug
                    problems[name] = Problem.boardLoad(error, board: name, in: workspace.problemContext(for: error))
                }
            }
            loadProblems = problems
            if boards.isEmpty {
                phase = .absent
            } else if sources.isEmpty, !failedSlugs.isEmpty {
                phase = .failed
            } else {
                phase = .ready
            }
            hasLoaded = true
            pendingBoards = 0
            await loadExtras(client)
        } catch BackendClient.Failure.http(404, _) {
            // No kanban plugin, or it's turned off: the Board isn't set up, so nothing shows.
            sources = [:]
            rebuild()
            hasLoaded = true
            phase = .absent
        } catch is CancellationError {
        } catch {
            Self.log.notice("bot cards: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            if !hasLoaded {
                hasLoaded = true
                phase = .failed
                if let workspace {
                    loadProblems = [nil: Problem.boardLoad(error, in: workspace.problemContext(for: error))]
                }
            }
        }
        skeletonTask?.cancel()
        showsSkeleton = false
    }

    /// Cards that wait on others: their detail says how many are still open, or that they were
    /// split (as the Board reads them).
    private func loadExtras(_ client: BackendClient) async {
        var wanted: [(board: String, id: String)] = []
        for (slug, source) in sources {
            for card in source.snapshot.cards where card.assignee == profile && card.column == "todo" && card.parentCount > 0 {
                wanted.append((slug, card.id))
            }
        }
        guard !wanted.isEmpty else { return }
        await withTaskGroup(of: (String, String, BoardCardExtras?).self) { group in
            for item in wanted {
                group.addTask { (item.board, item.id, try? await client.boardCard(item.id, board: item.board).extras) }
            }
            for await (slug, id, extras) in group {
                guard let extras else { continue }
                sources[slug]?.extras[id] = extras
            }
        }
        rebuild()
    }

    private func refresh(board slug: String) async {
        guard let client, sources[slug] != nil, let snapshot = try? await client.board(slug) else { return }
        sources[slug]?.snapshot = snapshot
        now = .now
        rebuild()
    }

    private func rebuild() {
        strip = BotTaskStrip(profile: profile, sources: order.compactMap { sources[$0] }, now: now)
        // A card's refusal leaves once it moves or goes.
        refusals = refusals.filter { id, refusal in strip.card(id)?.card.column == refusal.column }
        if isOpen { lookUpChats() }
    }

    // MARK: The list

    func setOpen(_ open: Bool) {
        guard open != isOpen else { return }
        isOpen = open
        if open {
            // A card may have started running since: look again each time the list opens.
            lookedUp = []
            lookUpChats()
        } else {
            refusals = [:]
            showsAll = false
        }
    }

    /// Which cards have a chat to open: a run in this gateway's own profile opens among the
    /// chats (as the Board's Watch does); otherwise the chat the card came from.
    private func lookUpChats() {
        let cards = strip.cards.filter { !lookedUp.contains($0.id) }
        guard !cards.isEmpty else { return }
        chatsTask?.cancel()
        let ownProfile = workspace?.bot.profileName ?? "default"
        let client = client
        chatsTask = Task { [weak self] in
            for item in cards {
                guard !Task.isCancelled else { return }
                var link: ChatLink?
                if let client, let folder = item.card.workspacePath, (item.card.assignee ?? "default") == ownProfile,
                   let id = try? await client.boardWorkerChat(folder: folder, profile: item.card.assignee) {
                    link = .worker(id)
                } else if let id = item.card.sessionID {
                    link = .origin(id)
                }
                guard !Task.isCancelled, let self else { return }
                self.chats[item.id] = link
                self.lookedUp.insert(item.id)
            }
        }
    }

    func showsMenu(_ item: BotTaskStrip.Card) -> Bool {
        chats[item.id] != nil || (item.canMarkDone && !saving.contains(item.id))
    }

    // MARK: Actions

    /// Inspect: the card on its Board.
    func inspect(_ item: BotTaskStrip.Card) {
        setOpen(false)
        workspace?.openCard(item.card.id, board: item.board, projectID: item.projectID)
    }

    /// Open Chat: the run's chat, else the chat the card came from.
    func openChat(_ item: BotTaskStrip.Card) {
        guard let workspace, let link = chats[item.id] else { return }
        setOpen(false)
        workspace.sidebarMode = .chats
        switch link {
        case .worker(let id):
            var session = HermesSession.opened(id: id)
            session.title = item.card.title
            session.source = "kanban"
            workspace.open(session)
        case .origin(let id):
            workspace.open(workspace.session(forKey: id) ?? .opened(id: id))
        }
    }

    /// Mark Done: `PATCH /tasks/{id} {status: "done"}`, where the board's workflow allows it.
    /// The card reads "Done · now" until Hermes answers; a refusal puts it back with Hermes's
    /// words under it, never trying again by itself.
    func markDone(_ item: BotTaskStrip.Card) async {
        guard item.canMarkDone, !saving.contains(item.id), let client else { return }
        refusals[item.id] = nil
        saving.insert(item.id)
        do {
            let answered = try await client.updateBoardCard(item.card.id, board: item.board, column: "done")
            var card = answered ?? item.card
            card.column = "done"
            if card.completedAt == nil { card.completedAt = .now }
            sources[item.board]?.snapshot.upsert(card)
            saving.remove(item.id)
            now = .now
            rebuild()
        } catch is CancellationError {
            saving.remove(item.id)
            return
        } catch {
            saving.remove(item.id)
            Self.log.notice("bot cards mark done: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
            let words = String(localized: "Couldn't mark it done. \(BoardCopy.message(for: error))")
            refusals[item.id] = Refusal(words: words, column: item.card.column)
            AccessibilityNotification.Announcement(words).post()
        }
        await refresh(board: item.board)
    }
}
