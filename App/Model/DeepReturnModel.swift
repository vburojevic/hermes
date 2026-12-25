import Foundation
import HermesKit
import SwiftUI

/// Verified deep return (`docs/checkpoints.md` §2.1): what a turn links to, checked on the gateway
/// when it's shown, and the way back to the turn after opening its Board card. One per gateway, so
/// nothing here can lead to another gateway's chat.
@MainActor
@Observable
final class DeepReturnModel {
    /// Out on a Board card from a turn: the card shows `deepReturnRevalidationBar` over itself.
    struct Trip: Equatable {
        let link: DeepReturnLink
        let anchor: DeepReturnAnchor
        let source: SidebarItem
        let mode: SidebarMode
    }

    /// Back on the turn. The chat scrolls to it once per `generation`.
    struct Landing: Equatable {
        let link: DeepReturnLink
        let anchor: DeepReturnAnchor?
        let source: SidebarItem
        let generation = UUID()

        /// Whether a chat's row is the turn come back to.
        func isOn(_ item: TranscriptItem) -> Bool {
            guard case .assistant(let turn) = item else { return false }
            return turn.id == link.turnID || turn.changesKey == link.turnID
        }

        static func == (lhs: Landing, rhs: Landing) -> Bool { lhs.generation == rhs.generation }
    }

    private(set) var trip: Trip?
    private(set) var landing: Landing?
    /// The landing the chat has scrolled to: the control it was left from takes the focus back, and
    /// a chat that comes back on screen doesn't go there again.
    private(set) var focusReturned: UUID?
    /// Why Back to Turn N didn't go: `profileMismatchRow`, or the turn is gone.
    private(set) var refusal: DeepReturnValidationOutcome?
    /// What each turn's links came to, by `key(_:in:)`.
    private(set) var outcomes: [String: DeepReturnValidationOutcome] = [:]
    private(set) var checking: Set<String> = []

    @ObservationIgnored private weak var workspace: BotWorkspace?
    /// The chat shown last. Its profile is the one Back to Turn N is checked against.
    @ObservationIgnored private var lastChat: SidebarItem?
    @ObservationIgnored private var checks: [String: Int] = [:]

    init(workspace: BotWorkspace) {
        self.workspace = workspace
    }

    // MARK: Scope

    private func profile(of chat: SidebarItem?) -> String {
        switch chat {
        case .bot(let name), .botChat(let name, _): name
        default: workspace?.bot.profileName ?? ""
        }
    }

    private func scope(profile: String) -> DeepReturnScope? {
        workspace.map { DeepReturnScope(gatewayID: $0.id, gatewayName: $0.bot.name, profile: profile) }
    }

    private static func sessionID(of conversation: ConversationModel) -> String? {
        conversation.sessionID ?? conversation.stableKey
    }

    /// The main area's selection changed. A chat other than the one landed in ends the landing.
    func selectionChanged(to item: SidebarItem?) {
        switch item {
        case .session, .bot, .botChat:
            // A refusal was about the chat before this one, so the way back is offered afresh.
            if lastChat != item { refusal = nil }
            lastChat = item
            if let landing, landing.source != item { self.landing = nil }
        case nil:
            landing = nil
        default:
            break
        }
    }

    // MARK: Checking a turn's links

    static func key(_ turnKey: String, in conversation: ConversationModel) -> String {
        "\(sessionID(of: conversation) ?? "")/\(turnKey)"
    }

    func outcome(for turnKey: String, in conversation: ConversationModel) -> DeepReturnValidationOutcome? {
        outcomes[Self.key(turnKey, in: conversation)]
    }

    /// Checks a turn's links on the gateway by their ids. The last check of a turn wins.
    func verify(_ turnKey: String, in conversation: ConversationModel) async {
        guard let workspace, let roster = workspace.roster, let session = Self.sessionID(of: conversation),
              let scope = scope(profile: conversation.gatewayProfileForCheckpoints ?? "") else { return }
        let key = Self.key(turnKey, in: conversation)
        let check = (checks[key] ?? 0) + 1
        checks[key] = check
        checking.insert(key)
        defer { if checks[key] == check { checking.remove(key) } }

        let checkpoints = conversation.checkpoints
        if roster.isConnected, checkpoints.list == nil { await checkpoints.refresh() }
        guard let turn = DeepReturnLink.turn(key: turnKey, in: conversation.items) else { return }
        let checkpoint = checkpoints.checkpoint(beforeTurn: turn.id)
        guard let link = DeepReturnLink.forTurn(
            key: turnKey, in: conversation.items, countsFromStart: !conversation.hasEarlierMessages,
            gatewayID: workspace.id, profile: scope.profile, sessionID: session, checkpointHash: checkpoint?.hash
        ) else { return }
        // Offline before the checkpoints were ever listed, "none recorded" would be a guess.
        if !roster.isConnected, !link.hasExplicitExternalLinks, checkpoints.list == nil {
            if checks[key] == check { outcomes[key] = nil }
            return
        }
        let client = roster.boardClient
        // Which board the open project has only stands in for a link that names none.
        let projectID = link.boardProjectID ?? workspace.currentProjectID
        let result = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: scope,
            turn: DeepReturnTurnSnapshot(turn: turn, sessionID: session, turnNumber: link.turnNumber,
                                         completedAt: turn.finishedAt ?? turn.startedAt, isRunning: conversation.isWorking),
            anchor: landing.flatMap { $0.link.turnID == link.turnID ? $0.anchor : nil },
            gatewayOnline: roster.isConnected,
            backendAvailable: roster.isConnected,
            fetchBoardCard: { id, slug in
                if let slug { return try await client.boardCard(id, board: slug) }
                let boards = try await client.boards()
                guard let board = boards.first(where: { projectID != nil && $0.projectID == projectID }) else {
                    throw URLError(.resourceUnavailable)
                }
                return try await client.boardCard(id, board: board.slug)
            },
            fetchCheckpointList: { try await checkpoints.listForDeepReturn() },
            fetchCheckpointDiff: { try await checkpoints.diffForDeepReturn($0) }
        )
        guard checks[key] == check, !Task.isCancelled else { return }
        outcomes[key] = result
    }

    // MARK: Out and back

    /// Opens the turn's Board card and keeps where the chat was: how far into the turn the view
    /// had scrolled, and the control it was opened from.
    func openBoardCard(of chain: DeepReturnVerifiedChain, from conversation: ConversationModel, focus: String) {
        let link = chain.link
        guard let workspace, let cardID = link.boardCardID,
              let source = lastChat ?? workspace.selection else { return }
        let offset = conversation.deepReturnOffset?(link.turnID)
        let trip = Trip(
            link: link,
            anchor: DeepReturnAnchor(gatewayID: link.gatewayID, profile: link.profile, sessionID: link.sessionID,
                                     turnID: link.turnID, turnNumber: link.turnNumber, scrollOffset: offset,
                                     focusedElementID: focus),
            source: source,
            mode: workspace.sidebarMode
        )
        self.trip = trip
        refusal = nil
        landing = nil
        // A link that names its board goes to that board, whichever project is open.
        if let project = chain.boardCard?.projectID ?? link.boardProjectID
            ?? (link.boardSlug == nil ? workspace.currentProjectID : nil) {
            conversation.shownInspector?.changesSheet = nil
            return go(out: trip, toCard: cardID, project: project, in: workspace)
        }
        Task { [weak self] in
            let boards = try? await workspace.roster?.boardClient.boards()
            guard let self, self.trip == trip else { return }
            if let project = boards?.first(where: { $0.slug == link.boardSlug })?.projectID {
                conversation.shownInspector?.changesSheet = nil
                go(out: trip, toCard: cardID, project: project, in: workspace)
            } else {
                self.trip = nil
                // Without an answer the card says the backend is away, with Retry.
                guard boards != nil else { return await verify(link.turnID, in: conversation) }
                conversation.checkpoints.overChanges {
                    $0.alert = String(localized: "This card's Board isn't in a project, so it can't open here.")
                }
            }
        }
    }

    #if os(iOS)
    /// The Changes sheet goes, then the project's home comes in place of the chat, then its Board,
    /// then the card, each once the one before it is at rest. Going anywhere else meanwhile calls
    /// the rest off.
    private func go(out trip: Trip, toCard cardID: String, project: String, in workspace: BotWorkspace) {
        let start = workspace.selection
        BoardStack.whenStill { [weak self] in
            guard let self, self.trip == trip, workspace.selection == start else { return }
            let board = workspace.board(for: project)
            board.openCardID = nil
            workspace.sidebarMode = .chats
            workspace.selection = .project(project)
            BoardStack.whenStill { [weak self] in
                guard self?.trip == trip, workspace.selection == .project(project) else { return }
                workspace.selection = .board(project)
                BoardStack.whenStill(.board) { [weak self] in
                    guard self?.trip == trip, workspace.selection == .board(project) else { return }
                    board.openCardID = cardID
                }
            }
        }
    }
    #else
    private func go(out trip: Trip, toCard cardID: String, project: String, in workspace: BotWorkspace) {
        workspace.openCard(cardID, board: trip.link.boardSlug, projectID: project)
    }
    #endif

    /// The trip a Board card belongs to: only the card it was opened from the turn with.
    func trip(forCard cardID: String) -> Trip? {
        trip?.link.boardCardID == cardID ? trip : nil
    }

    /// The Board card shown is the one a turn opened, so ⌘[ goes back to that turn.
    var canReturn: Bool {
        guard let trip, refusal == nil else { return false }
        return workspace?.shownBoard?.openCardID == trip.link.boardCardID
    }

    func bar(for trip: Trip) -> DeepReturnRevalidationBar? {
        scope(profile: trip.link.profile).map { DeepReturnRevalidationBar(scope: $0, link: trip.link, anchor: trip.anchor) }
    }

    /// The bar above the turn come back to.
    var landedBar: DeepReturnRevalidationBar? {
        guard let landing else { return nil }
        return scope(profile: landing.link.profile).map { DeepReturnRevalidationBar(scope: $0, link: landing.link, anchor: landing.anchor) }
    }

    /// Back to Turn N. With another profile's chat open since, it says so and stays: only
    /// `switchToTurn` goes to the turn's profile.
    func returnToTurn(reduceMotion: Bool) {
        guard let trip, let workspace, let active = scope(profile: profile(of: lastChat)) else { return }
        let outcome = DeepReturnRevalidator.validate(
            link: trip.link, activeScope: active, requestedGatewayName: workspace.bot.name,
            canExplicitlySwitch: true, turn: snapshot(for: trip), anchor: trip.anchor, backend: .available
        )
        switch outcome {
        case .refusedScopeMismatch, .missingTurn:
            withAnimation(Theme.Motion.refusal(reduceMotion: reduceMotion || PowerState.shared.isLowPower)) { refusal = outcome }
        default:
            land(trip)
        }
    }

    /// The person chose Switch to @profile on the refusal.
    func switchToTurn() {
        guard let trip else { return }
        land(trip)
    }

    /// Open Chat, on a turn its chat no longer has: the chat as it opens, with nothing to scroll to.
    func openChat() {
        guard let trip else { return }
        land(trip, onTurn: false)
    }

    /// Stay Here.
    func stay() {
        refusal = nil
    }

    private func land(_ trip: Trip, onTurn: Bool = true) {
        guard let workspace else { return }
        refusal = nil
        self.trip = nil
        landing = Landing(link: trip.link, anchor: trip.anchor, source: trip.source)
        // Nothing slides: the chat is there with the turn where it was.
        var instant = Transaction()
        instant.disablesAnimations = true
        #if os(iOS)
        guard case .board(let id) = workspace.selection else {
            return show(trip, onTurn: onTurn, in: workspace, with: instant)
        }
        // The Board is pushed over its project's home, and an iPhone pushes the card over the
        // Board. A chat selected under them left the Board on screen, so they go first, one at a
        // time and by what's selected: screens UIKit took off itself stopped the next Board from
        // opening. A picture of the card stays on top until the turn is in its place, and for two
        // seconds at most: one deadline for every step under it.
        let deadline = ContinuousClock.now + .seconds(2)
        let uncover = BoardStack.cover()
        withTransaction(instant) { workspace.shownBoard?.openCardID = nil }
        BoardStack.whenStill(until: deadline) { [weak self] in
            guard let self, landing?.source == trip.source, workspace.selection == .board(id) else { return uncover() }
            withTransaction(instant) { workspace.selection = .project(id) }
            BoardStack.whenStill(.home, until: deadline) { [weak self] in
                guard let self, landing?.source == trip.source, workspace.selection == .project(id) else { return uncover() }
                show(trip, onTurn: onTurn, in: workspace, with: instant)
                uncoverOnceLanded(uncover, until: min(deadline, .now + .milliseconds(500)))
            }
        }
        #else
        guard case .board(let id) = workspace.selection else {
            return show(trip, onTurn: onTurn, in: workspace, with: instant)
        }
        // The Board is pushed over its project's home here too. A chat selected straight from it
        // took the home away with the Board still on top, so the home comes back first.
        withTransaction(instant) {
            workspace.shownBoard?.openCardID = nil
            workspace.selection = .project(id)
        }
        NextFrame.run { [weak self] in
            guard let self, landing?.source == trip.source, workspace.selection == .project(id) else { return }
            show(trip, onTurn: onTurn, in: workspace, with: instant)
        }
        #endif
    }

    #if os(iOS)
    /// Shows the chat once it has scrolled to the turn, or at the deadline as it is: a chat that
    /// has to load first gets half a second.
    private func uncoverOnceLanded(_ uncover: @escaping @MainActor () -> Void,
                                   until deadline: ContinuousClock.Instant) {
        NextFrame.run { [weak self] in
            guard let self, let landing, landing.generation != focusReturned, .now < deadline else { return uncover() }
            uncoverOnceLanded(uncover, until: deadline)
        }
    }
    #endif

    private func show(_ trip: Trip, onTurn: Bool, in workspace: BotWorkspace, with transaction: Transaction) {
        withTransaction(transaction) {
            workspace.sidebarMode = trip.mode
            workspace.selection = trip.source
        }
        workspace.showSelection()
        if !onTurn { landing = nil }
    }

    /// The turn as its chat has it. A chat that isn't loaded any more is taken at its word: it
    /// loads on the way back.
    private func snapshot(for trip: Trip) -> DeepReturnTurnSnapshot? {
        guard let conversation = conversation(for: trip.source) else { return nil }
        if let turn = DeepReturnLink.turn(key: trip.link.turnID, in: conversation.items) {
            return DeepReturnTurnSnapshot(turn: turn, sessionID: trip.link.sessionID, turnNumber: trip.link.turnNumber)
        }
        guard conversation.items.isEmpty else { return nil }
        return DeepReturnTurnSnapshot(turnID: trip.link.turnID, turnNumber: trip.link.turnNumber,
                                      sessionID: trip.link.sessionID)
    }

    private func conversation(for source: SidebarItem) -> ConversationModel? {
        guard let workspace else { return nil }
        return switch source {
        case .session(let key): workspace.conversation(forKey: key)
        case .bot(let name): workspace.roster?.conversation(for: name)
        case .botChat(let name, let id): workspace.roster?.chatConversation(name, chatID: id)
        default: nil
        }
    }

    // MARK: Landing

    /// The landing of a chat's turn, while it's the one come back to.
    func landing(in conversation: ConversationModel) -> Landing? {
        guard let landing, landing.link.sessionID == Self.sessionID(of: conversation) else { return nil }
        return landing
    }

    /// The landing the chat still has to scroll to.
    func pendingLanding(in conversation: ConversationModel) -> Landing? {
        landing(in: conversation).flatMap { $0.generation == focusReturned ? nil : $0 }
    }

    /// The chat has scrolled to `landing`.
    func landingArrived(_ landing: Landing) {
        focusReturned = landing.generation
    }

    /// Back to Turn N on the turn itself: scrolls there again.
    func landAgain() {
        guard let landing else { return }
        self.landing = Landing(link: landing.link, anchor: landing.anchor, source: landing.source)
    }

    /// Esc, or a new message: the turn is an ordinary one again.
    func endLanding() {
        landing = nil
    }

    func behavior(for landing: Landing, reduceMotion: Bool) -> DeepReturnNavigationBehavior {
        .forEnvironment(reduceMotion: reduceMotion, lowPowerMode: PowerState.shared.isLowPower,
                        turnNumber: landing.link.turnNumber)
    }
}

#if os(iOS)
/// The Board's place in the window's navigation. What's on it follows from what's selected; this
/// only reads when a screen has come or gone, and hides the steps back.
@MainActor
private enum BoardStack {
    /// What has to be on top before something runs.
    enum Top {
        case anything, home, board
    }

    /// Keeps the window looking as it is while the screens under it change, and changes them
    /// without a slide, which SwiftUI's own way back always has. The closure ends both.
    static func cover() -> @MainActor () -> Void {
        let window = root?.view.window
        let picture = window?.snapshotView(afterScreenUpdates: false)
        if let picture { window?.addSubview(picture) }
        UIView.setAnimationsEnabled(false)
        return {
            UIView.setAnimationsEnabled(true)
            picture?.removeFromSuperview()
        }
    }

    /// Runs something once no sheet is up, no screen is sliding and `top` is on. After two seconds
    /// it goes ahead anyway.
    static func whenStill(_ top: Top = .anything, until deadline: ContinuousClock.Instant = .now + .seconds(2),
                          _ action: @escaping @MainActor () -> Void) {
        NextFrame.run {
            if isStill(top) || .now >= deadline {
                action()
            } else {
                whenStill(top, until: deadline, action)
            }
        }
    }

    private static func isStill(_ top: Top) -> Bool {
        guard let root, let stack = stack(in: root) else { return true }
        guard root.presentedViewController == nil, stack.transitionCoordinator == nil else { return false }
        let hasBoard = stack.viewControllers.count > homeIndex(in: stack) + 1
        return switch top {
        case .anything: true
        case .home: !hasBoard
        case .board: hasBoard
        }
    }

    private static var root: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.compactMap(\.keyWindow).first { $0.windowScene?.activationState == .foregroundActive }?.rootViewController
    }

    private static func stack(in root: UIViewController) -> UINavigationController? {
        stacks(in: root).max { $0.viewControllers.count < $1.viewControllers.count }
    }

    /// A collapsed window has the chat list under the project's home.
    private static func homeIndex(in stack: UINavigationController) -> Int {
        stack.splitViewController?.isCollapsed == true ? 1 : 0
    }

    private static func stacks(in screen: UIViewController) -> [UINavigationController] {
        [screen as? UINavigationController].compactMap(\.self) + screen.children.flatMap(stacks(in:))
    }
}
#endif
