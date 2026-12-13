import HermesKit
import os
import SwiftUI

/// The split view's sidebar: the gateway, Chats | Bots, search, the navigation rows, then the
/// history or the roster (Elyx `blocks/sidebar.elyx`). On iPad and Mac it carries its own header
/// and the connection footer. On iPhone it is the first screen: the gateway is the large title
/// (its menu switches gateways), the connection its subtitle (from AX1 up the list's first row),
/// Settings top right, and the filter,
/// search and compose sit in the bottom bar (`docs/design-to-swiftui.md` §6).
struct SidebarView: View {
    @Bindable var workspace: BotWorkspace

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(AppModel.self) private var app
    #if os(iOS)
    @Environment(\.sidebarIsCompact) private var windowIsCompact
    @FocusState private var searchFocused: Bool
    #else
    @Environment(\.windowIsNarrow) private var windowIsNarrow
    #endif
    @State private var renaming: HermesSession?
    @State private var renameText = ""
    @State private var deleting: HermesSession?
    @State private var actionError: HermesError?
    /// Until the window is on screen the chats list one screenful, so the window shows without
    /// laying out every kept chat first (`docs/inbox.md` §1).
    @State private var isFirstFrame = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var query: String { workspace.searchText.trimmingCharacters(in: .whitespaces) }
    private var isSearching: Bool { !query.isEmpty }

    /// iPhone's connection status: the subtitle under the large title, or from AX1 up the list's
    /// first row, where it wraps instead of being cut off (`docs/design-to-swiftui.md` §6).
    private var statusPlacement: ConnectionStatusPlacement {
        ConnectionStatusPlacement(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize, isSearching: isSearching)
    }

    /// iPad and iPhone Duo: the footer pinned under the list, or from AX1 up the list's last row,
    /// so a short sidebar keeps room for the list (`docs/inbox.md` §6).
    private var footerPlacement: SidebarFooterPlacement {
        #if os(iOS)
        SidebarFooterPlacement(isAccessibilitySize: dynamicTypeSize.isAccessibilitySize)
        #else
        .pinned
        #endif
    }

    /// iPhone (and an iPad window as narrow as one): the list is a screen of its own.
    private var isCompact: Bool {
        #if os(iOS)
        windowIsCompact
        #else
        false
        #endif
    }

    /// Bots mode, when this gateway has a Hermes backend linked.
    private var botRoster: BotRoster? {
        workspace.sidebarMode == .bots ? workspace.roster : nil
    }

    /// The roster order, only in Bots mode, so reorders animate without Chats mode
    /// observing the roster.
    private var botOrder: [String] {
        botRoster?.visibleBots.map(\.name) ?? []
    }

    /// The chats in order, only in Chats mode: a chat with new activity springs to the top
    /// (`docs/inbox.md` §3).
    private var chatOrder: [String] {
        botRoster == nil && !isSearching ? workspace.inboxSessions.map(\.stableID) : []
    }

    private var listMotion: Animation {
        reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85)
    }

    private var searchPrompt: String {
        botRoster == nil ? String(localized: "Search chats") : String(localized: "Search Bots")
    }

    var body: some View {
        lists
            // Plain rows: the sidebar list style adds its own insets and selection, which the
            // design doesn't use.
            .listStyle(.plain)
            .scrollContentBackground(isCompact ? .automatic : .hidden)
            .environment(\.defaultMinListRowHeight, 10)
            .environment(\.sidebarShowsSelection, !isCompact)
            .onAppear { workspace.activity.listAppeared() }
            .task {
                #if os(macOS)
                // The list's own task runs before the window's first frame is drawn.
                await WindowOnScreen.wait()
                #endif
                isFirstFrame = false
                LaunchTrace.mark("every chat listed (\(workspace.inboxSessions.count))", id: "every chat listed")
            }
            .onDisappear { workspace.activity.listDisappeared() }
            .modifier(ArchivedToast(workspace: workspace) { actionError = $0 })
            .sensoryFeedback(.selection, trigger: workspace.sidebarMode)
            .refreshable { await refresh() }
            // Bars, not insets: rows scrolling under the header and footer get the soft scroll-edge
            // effect. iPhone has neither: its navigation bar and toolbar say the same.
            .safeAreaBar(edge: .top, spacing: 0) {
                if !isCompact { header }
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if !isCompact, footerPlacement == .pinned { SidebarFooter(workspace: workspace) }
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .overlay {
                if isCompact || !footerPlacement.showsStatesInList {
                    stateView
                        .padding(.top, isSearching ? 0 : navigationHeight)
                }
            }
            .toolbar { toolbar }
            #if os(iOS)
            .modifier(CompactListChrome(workspace: workspace, isCompact: isCompact, statusPlacement: statusPlacement, prompt: searchPrompt, searchFocused: $searchFocused))
            .onChange(of: router?.sidebarSearchFocus) { if isCompact { searchFocused = true } }
            #endif
            // The chats search follows the field; Bots mode filters the roster itself.
            .onChange(of: workspace.searchText, initial: true) {
                let text = botRoster == nil ? workspace.searchText : ""
                if workspace.search.query != text { workspace.search.query = text }
            }
            .onChange(of: workspace.sidebarMode) {
                if botRoster != nil { workspace.search.clear() }
            }
            .alert("Rename Chat", isPresented: renameBinding) {
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { commitRename() }
                    .keyboardShortcut(.defaultAction)
            }
            .alert(
                deleting.map { String(localized: "Delete “\($0.displayTitle)”?") } ?? "",
                isPresented: deleteBinding,
                presenting: deleting
            ) { session in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(session) }
            } message: { session in
                if workspace.waitingChat(forKey: session.stableID) != nil {
                    Text("Its message waits for \(workspace.bot.name) and won't be sent.")
                } else {
                    Text("The conversation is removed from Hermes on every device.")
                }
            }
            .alert("Something went wrong", isPresented: errorBinding, presenting: actionError) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.errorDescription ?? "")
            }
    }

    #if os(macOS)
    /// Chats and Bots each keep a list of their own, with its rows, their measured heights and
    /// its scroll position, and switching shows one and hides the other. With one list for both,
    /// each switch replaced every row: AppKit diffed the whole list and measured each new row's
    /// height again, which held up the window (`docs/inbox.md` §5).
    private var lists: some View {
        ZStack {
            // The search belongs to the list that's shown; the hidden one keeps what it showed,
            // and a switch clears the search anyway.
            KeptList(isShown: botRoster == nil) {
                rowContent(roster: nil, searching: botRoster == nil && isSearching)
            }
            .animation(listMotion, value: keptChatOrder)
            if let roster = workspace.roster {
                KeptList(isShown: botRoster != nil) {
                    rowContent(roster: roster, searching: botRoster != nil && isSearching)
                }
                .animation(listMotion, value: roster.visibleBots.map(\.name))
            }
        }
    }

    /// The chats in order whichever list is shown, so a switch alone never animates the chats
    /// list (`docs/inbox.md` §3).
    private var keptChatOrder: [String] {
        botRoster == nil && isSearching ? [] : workspace.inboxSessions.map(\.stableID)
    }
    #else
    /// One list for every mode, filter and search, with no identity that changes when a reply
    /// arrives: VoiceOver's place and the scroll position survive (`docs/inbox.md` §6).
    private var lists: some View {
        List { rowContent(roster: botRoster, searching: isSearching) }
            .animation(listMotion, value: botOrder)
            .animation(listMotion, value: chatOrder)
    }
    #endif

    /// The rows of the list for `roster`'s Bots, or for the chats when it's nil. In Bots mode the
    /// roster filters itself by the search.
    @ViewBuilder
    private func rowContent(roster botRoster: BotRoster?, searching isSearching: Bool) -> some View {
        if isCompact, statusPlacement.showsRow {
            // The connection under the large title at the accessibility sizes, above the Chats /
            // Bots switch, or above Tasks without Bot Mode. It isn't a button.
            ConnectionStatusLabel(workspace: workspace)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 10)
                .modifier(SidebarRowInsets())
        }
        if isCompact, !isSearching, workspace.roster != nil {
            // Chats | Bots under the large title, scrolling with the list.
            SidebarModeSwitcher(mode: $workspace.sidebarMode, unread: workspace.unread)
                .padding(.bottom, 8)
                .modifier(SidebarRowInsets())
        }
        if !isSearching {
            navigationRows(roster: botRoster)
            if botRoster == nil, workspace.showsProjects {
                ProjectSidebarSection(workspace: workspace)
            }
            // A Problem card is taller than the space under the rows, so it is a row of its own
            // below them, scrolling with them, rather than a centred overlay that would cover
            // them (`docs/errors.md` §5).
            if botRoster == nil, let problem = failedProblem {
                problemCard(problem)
                    .padding(.top, 8)
                    .modifier(SidebarRowInsets())
            } else if let roster = botRoster, let problem = botsProblem(roster) {
                botsProblemCard(problem, roster: roster)
                    .padding(.top, 8)
                    .modifier(SidebarRowInsets())
            }
        }
        if botRoster != nil || !isSearching {
            // The filter that's on, above the rows it narrows (`docs/inbox.md` §5a).
            InboxFilterSummary(workspace: workspace)
        }
        if let botRoster {
            BotRosterSections(roster: botRoster, workspace: workspace)
        } else if isSearching {
            // What was said, not only titles (`docs/search.md`).
            SearchResultsSection(workspace: workspace)
        } else {
            sessionSections
        }
        if !isCompact, footerPlacement.showsStatesInList {
            // Under the rows and above the footer, so neither covers the other (`docs/inbox.md` §6).
            stateView
                .padding(.vertical, 24)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        if !isCompact, footerPlacement == .lastRow {
            SidebarFooter(workspace: workspace)
                .listRowInsets(EdgeInsets())
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(iOS)
        if isCompact {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { router?.sheet = .settings }
            }
            // Both tabs filter: Chats by Show and Only, Bots by Only (`docs/inbox.md` §5a).
            ToolbarItem(placement: .bottomBar) { InboxFilterButton(workspace: workspace) }
            DefaultToolbarItem(kind: .search, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) { compose }
        } else {
            ToolbarItem(placement: .topBarTrailing) { InboxFilterButton(workspace: workspace) }
        }
        #else
        // In a narrow window the filter sits in the top row of the sidebar over the chat; in the
        // toolbar it would only wait in the » overflow while the sidebar is put away.
        ToolbarItem(placement: .automatic) { InboxFilterButton(workspace: workspace) }
            .hidden(windowIsNarrow)
        #endif
    }

    /// iPhone's compose: a new chat, or in Bots mode a new Bot or group chat.
    @ViewBuilder
    private var compose: some View {
        if let roster = botRoster {
            Menu {
                Button("New Bot", systemImage: "plus") { roster.isCreatingBot = true }
                    .disabled(!roster.isConnected)
                if roster.groupRooms.isAvailable {
                    Button("New Group Chat", systemImage: "person.3") { roster.isCreatingGroup = true }
                        .disabled(!roster.isConnected || roster.visibleBots.count < 2)
                }
            } label: {
                Label("New", systemImage: "person.badge.plus")
            }
            .accessibilityIdentifier("sidebar.compose")
        } else {
            Button("New Chat", systemImage: "square.and.pencil") { workspace.startNewChat() }
                .accessibilityIdentifier("sidebar.compose")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 10) {
            BotSwitcher(workspace: workspace)
            if workspace.roster != nil {
                SidebarModeSwitcher(mode: $workspace.sidebarMode, unread: workspace.unread)
            }
            SearchField(text: $workspace.searchText, prompt: searchPrompt, focusRequest: router?.sidebarSearchFocus ?? 0)
        }
        #if os(macOS)
        .padding(.horizontal, 12)
        .padding(.top, 2)
        #else
        .padding(.horizontal, 16)
        .padding(.top, 8)
        #endif
        .padding(.bottom, 8)
    }

    // MARK: Navigation rows

    @ViewBuilder
    private func navigationRows(roster botRoster: BotRoster?) -> some View {
        if let roster = botRoster {
            DestinationRow(workspace: workspace, title: "All Bots", symbol: "square.grid.2x2", item: nil)
            // On iPhone these are the compose menu's.
            if !isCompact {
                SidebarNavRow(title: "New Bot", symbol: "plus", shortcut: "⇧⌘N") {
                    roster.isCreatingBot = true
                }
                .disabled(!roster.isConnected)
                if roster.groupRooms.isAvailable {
                    SidebarNavRow(title: "New Group Chat", symbol: "person.3") {
                        roster.isCreatingGroup = true
                    }
                    .disabled(!roster.isConnected || roster.visibleBots.count < 2)
                }
            }
        }
        DestinationRow(workspace: workspace, title: "Tasks", symbol: "calendar.badge.clock", item: .tasks, shortcut: "⇧⌘1")
            #if os(macOS)
            // Tasks is in both lists, near the top, so each list finds its scroll view here. A
            // search hides it, but each list is first drawn without one: the search starts empty
            // and a switch clears it.
            .background(KeptListAnchor())
            #endif
        DestinationRow(workspace: workspace, title: "Skills", symbol: "book.closed", item: .skills, shortcut: "⇧⌘2")
    }

    /// The rows above the list's own (the mode switcher, navigation rows and the Projects
    /// section), so states centre in the space below them.
    private var navigationHeight: CGFloat {
        // The filter's heading card (`InboxFilterSummary`) sits above the list's own rows too.
        let switcher: CGFloat = (isCompact && workspace.roster != nil ? 46 : 0) + (workspace.sidebarFilter != .all ? 60 : 0)
        guard botRoster == nil else { return switcher + CGFloat(isCompact ? 3 : 4) * SidebarMetrics.rowHeight }
        guard workspace.showsProjects else { return switcher + 2 * SidebarMetrics.rowHeight }
        let projects = workspace.projects!
        guard projects.isAvailable else { return switcher + 2 * SidebarMetrics.rowHeight }
        let expanded = UserDefaults.standard.object(forKey: "sidebar.projectsExpanded") as? Bool ?? false
        let rows = expanded ? projects.sidebarProjects.count + 1 : 0
        return switcher + CGFloat(2 + rows) * SidebarMetrics.rowHeight + 38
    }

    // MARK: Sessions

    @ViewBuilder
    private var sessionSections: some View {
        let shown = workspace.inboxSessions
        let listed = ChatListSnapshot.listed(shown, firstFrame: isFirstFrame)
        // Each row learns the key of the row under it, so it can drop its hairline above the
        // selection while the selection is still read only by the rows (`docs/inbox.md` §2).
        ForEach(InboxRowChrome.rowsBelow(listed) { $0.stableID }, id: \.row.stableID) { pair in
            sessionRow(pair.row, below: pair.below)
        }
        // Nothing goes below a list cut for the first frame: it is whole a moment later.
        let isWhole = listed.count == shown.count
        if isWhole, workspace.inboxFilter == .unread, !shown.isEmpty {
            // Mark All as Read, at the end of the Unread list as in the filter menu
            // (`docs/inbox.md` §5).
            Button("Mark All as Read") {
                Task { await workspace.unread.markAllRead(workspace.unreadChatKeys) }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.primaryText)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .modifier(SidebarRowInsets())
        }
        if isWhole, workspace.hasMoreSessions && workspace.inboxFilter == .all {
            SkeletonRows(count: 2)
                .padding(.vertical, 8)
                .modifier(SidebarRowInsets())
                // Keyed to the paging position: a page can bring too few rows the list shows to
                // push these off screen (This App on a gateway used mostly from Telegram), and
                // they would then wait for a scroll that can't come (`docs/inbox.md` §5).
                .task(id: workspace.nextSessionOffset) { await workspace.loadMoreSessions() }
        }
    }

    @ViewBuilder
    private func sessionRow(_ session: HermesSession, below: String?) -> some View {
        if workspace.waitingChat(forKey: session.stableID) != nil {
            waitingRow(session, below: below)
        } else {
            listedRow(session, below: below)
        }
    }

    /// A new chat whose first message waits for the gateway (`docs/chat.md` §4): nothing to mark,
    /// pin or archive on Hermes yet, so Delete is all it offers.
    @ViewBuilder
    private func waitingRow(_ session: HermesSession, below: String?) -> some View {
        SessionRow(session: session, below: below, workspace: workspace)
            .contextMenu {
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = session }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = session }
            }
            // VoiceOver on iPhone and iPad already offers the swipe actions as the row's actions.
            #if os(macOS)
            .accessibilityAction(named: Text("Delete")) { deleting = session }
            #endif
    }

    @ViewBuilder
    private func listedRow(_ session: HermesSession, below: String?) -> some View {
        let key = session.stableID
        let isUnread = workspace.unread.badge(for: key).isUnread || workspace.unread.readMark(for: key) == .markedUnread
        let muted = workspace.unread.isMuted(key)
        SessionRow(session: session, below: below, workspace: workspace)
            .contextMenu { contextMenu(for: session) }
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button(isUnread ? "Read" : "Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") { toggleRead(key, isUnread: isUnread) }
                    .tint(Theme.swipeAction)
                Button(session.pinned ? "Unpin" : "Pin", systemImage: session.pinned ? "pin.slash" : "pin") { togglePin(session) }
                    .tint(Theme.swipeActionQuiet)
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(muted ? "Unmute" : "Mute", systemImage: muted ? "bell" : "bell.slash") { toggleMute(key, muted: muted) }
                    .tint(Theme.swipeActionQuiet)
                Button("Archive", systemImage: "archivebox") { archive(session) }
                    .tint(Theme.swipeActionQuiet)
            }
            // VoiceOver on iPhone and iPad already offers the swipe actions as the row's actions.
            #if os(macOS)
            .accessibilityAction(named: isUnread ? Text("Mark as Read") : Text("Mark as Unread")) { toggleRead(key, isUnread: isUnread) }
            .accessibilityAction(named: session.pinned ? Text("Unpin") : Text("Pin")) { togglePin(session) }
            .accessibilityAction(named: muted ? Text("Unmute") : Text("Mute")) { toggleMute(key, muted: muted) }
            .accessibilityAction(named: Text("Archive")) { archive(session) }
            #endif
    }

    private func toggleRead(_ key: String, isUnread: Bool) {
        if isUnread { workspace.unread.markRead(key) } else { workspace.unread.markUnread(key) }
    }

    private func togglePin(_ session: HermesSession) {
        Task { await run { try await workspace.setPinned(session, !session.pinned) } }
    }

    /// Swiped: until turned back on (a swipe undoes it); the menu offers the shorter ones.
    private func toggleMute(_ key: String, muted: Bool) {
        if muted { workspace.unread.unmute(key) } else { workspace.unread.mute(key, for: .untilTurnedOff) }
    }

    private func archive(_ session: HermesSession) {
        Task { await run { try await workspace.archive(session) } }
    }

    @ViewBuilder
    private func contextMenu(for session: HermesSession) -> some View {
        let key = session.stableID
        let isUnread = workspace.unread.badge(for: key).isUnread || workspace.unread.readMark(for: key) == .markedUnread
        Button(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") {
            toggleRead(key, isUnread: isUnread)
        }
        Button(session.pinned ? "Unpin" : "Pin", systemImage: session.pinned ? "pin.slash" : "pin") {
            togglePin(session)
        }
        MuteMenu(unread: workspace.unread, key: key)
        Divider()
        Button("Rename…", systemImage: "pencil") {
            renameText = session.title ?? ""
            renaming = session
        }
        if workspace.projects.isAvailable {
            Button("Move to Project…", systemImage: "folder") {
                workspace.projects.movingSession = session
            }
        }
        if workspace.capabilities?.features.sessionFork != false {
            Button("Branch", systemImage: "arrow.triangle.branch") {
                Task { await run { try await workspace.fork(session) } }
            }
        }
        // Checkpoints live on the gateway's socket (Bot Mode).
        if workspace.roster?.isConnected == true {
            Button("Checkpoints…", systemImage: "clock.arrow.circlepath") {
                workspace.showCheckpoints(for: session)
            }
        }
        Button("Copy Session ID", systemImage: "number") {
            Pasteboard.copy(session.id)
        }
        #if os(macOS)
        // No swipe without a trackpad: Archive is here too.
        Button("Archive", systemImage: "archivebox") {
            archive(session)
        }
        #endif
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) {
            deleting = session
        }
    }

    // MARK: States

    @ViewBuilder
    private var stateView: some View {
        if let roster = botRoster {
            botsState(roster)
        } else if isSearching {
            if workspace.search.isEmpty {
                SearchEmptyState(search: workspace.search)
            }
        } else if workspace.showHoldsNothing {
            // The gateway has chats, none of them from where Show looks (`docs/inbox.md` §5), so
            // that is what an Only on top of it shows too.
            CaughtUpState(show: workspace.inboxShow)
        } else if workspace.inboxFilter != .all {
            if workspace.inboxSessions.isEmpty {
                CaughtUpState(filter: workspace.inboxFilter)
            }
        } else if workspace.allSessions.isEmpty, !workspace.isLoadingSessions {
            // Nothing at all, runs included: on a gateway with only runs, Scheduled Tasks lists them.
            switch workspace.connection {
            case .online:
                SidebarState(
                    symbol: "bubble.left.and.bubble.right",
                    title: String(localized: "No chats yet"),
                    message: String(localized: "Your conversations with \(workspace.bot.name) appear here, including ones from Telegram, Discord and the CLI.")
                )
            case .connecting, .idle:
                SidebarState(isLoading: true, title: String(localized: "Connecting to \(workspace.bot.name)…"))
            case .failed:
                // What failed, why and its fix, with Check Again, is a row of the list
                // (`failedProblem`, `docs/errors.md` §5, `docs/connections.md` §5.3).
                EmptyView()
            }
        }
    }

    /// The gateway's problem while it has failed and no chat is listed, the case `stateView`
    /// draws for the chats list.
    private var failedProblem: Problem? {
        guard !workspace.showHoldsNothing, workspace.inboxFilter == .all,
              workspace.allSessions.isEmpty, !workspace.isLoadingSessions,
              case .failed = workspace.connection else { return nil }
        return workspace.problem
    }

    private func problemCard(_ problem: Problem) -> some View {
        ProblemHost(problem: problem, make: { problem in
            workspace.problemPresenter(for: problem) { action in
                router?.perform(action, for: workspace, botMode: false)
            }
        }) { ProblemCard(presenter: $0) }
        .environment(\.problemIsNarrow, !isCompact)
    }

    /// What stopped Bot Mode while no Bot is listed. With Bots already listed the rows stay under
    /// a quiet line (`BotRefreshLine`); with none, the card says what stopped it and its one fix
    /// (`docs/errors.md` §7.2, `docs/setup.md` §4.1).
    private func botsProblem(_ roster: BotRoster) -> Problem? {
        guard !roster.hasLoaded else { return nil }
        switch roster.state {
        case .signInRequired(let problem), .failed(let problem): return problem
        case .connecting, .idle, .online: return nil
        }
    }

    private func botsProblemCard(_ problem: Problem, roster: BotRoster) -> some View {
        ProblemHost(problem: problem, make: { problem in
            roster.problemPresenter(for: problem) { action in
                if let workspace = roster.workspace {
                    router?.perform(action, for: workspace, botMode: true)
                }
            }
        }) { ProblemCard(presenter: $0) }
        .environment(\.problemIsNarrow, !isCompact)
    }

    @ViewBuilder
    private func botsState(_ roster: BotRoster) -> some View {
        switch roster.state {
        case .connecting, .idle:
            if !roster.hasLoaded {
                SidebarState(isLoading: true, title: String(localized: "Connecting to your Bots…"))
            }
        case .signInRequired, .failed:
            // The card is a row of the list (`botsProblem`).
            EmptyView()
        case .online:
            if roster.hasLiveList, roster.profiles.isEmpty {
                SidebarState(
                    symbol: "face.smiling",
                    title: String(localized: "No Bots yet"),
                    message: String(localized: "Create one to give it a name, a face and its own chat."),
                    actionTitle: String(localized: "New Bot")
                ) {
                    roster.isCreatingBot = true
                }
            } else if isSearching, workspace.botInboxFilter == .all,
                      !roster.profiles.contains(where: { $0.matchesInboxQuery(query) }) {
                // Under a filter the list says what it missed itself (`bots.filter.empty`).
                SidebarState(symbol: "magnifyingglass", title: String(localized: "No Bots match “\(query)”"))
            }
        }
    }

    // MARK: Actions

    private func refresh() async {
        if let botRoster {
            await botRoster.refresh()
        } else {
            await workspace.refreshSessions()
        }
    }

    private func commitRename() {
        guard let session = renaming else { return }
        let title = renameText
        Task { await run { try await workspace.rename(session, to: title) } }
    }

    private func delete(_ session: HermesSession) {
        Task { await run { try await workspace.delete(session) } }
    }

    private func run(_ action: () async throws -> Void) async {
        do {
            try await action()
        } catch {
            actionError = error as? HermesError ?? .invalidResponse(error.localizedDescription)
        }
    }

    private var renameBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var deleteBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }
}

/// A chat in the list. It reads the selection and its state itself, so picking a chat redraws
/// rows, not the whole sidebar.
private struct SessionRow: View {
    let session: HermesSession
    /// The key of the chat under this one; nil for the last row.
    let below: String?
    let workspace: BotWorkspace

    @Environment(\.sidebarShowsSelection) private var showsSelection

    var body: some View {
        let item = SidebarItem.session(session.stableID)
        let isSelected = workspace.selection == item
        let separates = InboxRowChrome.showsSeparator(
            isLit: isSelected && showsSelection,
            rowBelowIsLit: showsSelection && below.map { workspace.selection == .session($0) } == true,
            isLast: below == nil
        )
        Group {
            if workspace.inboxFilter == .needsYou {
                // Under Needs You a row opens what Hermes is asking (`docs/inbox.md` §5a).
                InboxRequestRow(key: session.stableID, conversation: workspace.loadedConversation(forKey: session.stableID),
                                workspace: workspace, asker: String(localized: "Hermes"), isSelected: isSelected,
                                height: InboxMetrics.rowHeight, openChat: { workspace.pick(item) }) {
                    ChatInboxRow(session: session, workspace: workspace)
                }
            } else {
                SidebarRow(isSelected: isSelected, height: InboxMetrics.rowHeight) {
                    workspace.pick(item)
                } label: {
                    ChatInboxRow(session: session, workspace: workspace)
                }
            }
        }
        // On the row's content, which the list insets to the text on both sides (`chatRow.rule`).
        .overlay(alignment: .bottom) {
            if separates { RowSeparator() }
        }
        #if DEBUG
        .onAppear { LaunchTrace.mark("first chat row on screen (\(workspace.sessions.count) chats)", id: "first chat row") }
        #endif
    }
}

/// All Bots, Tasks, Skills: reads the selection itself, like `SessionRow`.
private struct DestinationRow: View {
    let workspace: BotWorkspace
    let title: LocalizedStringKey
    let symbol: String
    let item: SidebarItem?
    var shortcut: String?

    var body: some View {
        SidebarNavRow(title: title, symbol: symbol, isSelected: workspace.selection == item, shortcut: shortcut) {
            workspace.pick(item)
        }
    }
}

/// The gateway in front, and a menu to switch or add one (iPad and Mac; on iPhone the toolbar's
/// `GatewayToolbarMenu`).
struct BotSwitcher: View {
    let workspace: BotWorkspace

    private var statusLine: String {
        switch workspace.connection {
        case .online where workspace.isBusy: String(localized: "Connected · \(workspace.bot.name) is busy, replies are slow")
        case .online(let version): version.map { String(localized: "Connected to Hermes \($0)") } ?? String(localized: "Connected")
        case .connecting where workspace.isBusy: String(localized: "Waiting for \(workspace.bot.name), it's busy…")
        case .connecting, .idle: String(localized: "Connecting…")
        case .failed: String(localized: "Offline")
        }
    }

    var body: some View {
        Menu {
            GatewayMenuContent(workspace: workspace)
        } label: {
            HStack(spacing: 10) {
                BotAvatar(bot: workspace.bot, size: SidebarMetrics.avatarSize)
                Text(workspace.bot.name)
                    .font(SidebarMetrics.gatewayFont)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                Spacer(minLength: 0)
            }
            .frame(minHeight: SidebarMetrics.avatarSize + 12)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Gateway: \(workspace.bot.name), \(statusLine)")
        .accessibilityHint("Switch Hermes gateways")
    }
}

/// The gateways to switch between, then Add Gateway, Pair a Device and Edit Gateways.
struct GatewayMenuContent: View {
    let workspace: BotWorkspace
    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.displayScale) private var displayScale
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        Section("Hermes Gateways") {
            ForEach(app.bots) { bot in
                // This window's gateway: switching here leaves the other windows on theirs.
                Toggle(isOn: Binding(get: { bot.id == workspace.id }, set: { if $0 { app.select(bot.id, in: router?.windowID) } })) {
                    Label {
                        Text(bot.name)
                        Text(subtitle(for: bot))
                    } icon: {
                        GatewayAvatarImage(bot: bot, scale: displayScale)
                    }
                }
            }
        }
        Divider()
        Button("Add Gateway…", systemImage: "plus") {
            router?.sheet = .addGateway
        }
        Button("Pair a Device…", systemImage: "qrcode") {
            router?.sheet = .pairing(workspace.bot.id)
        }
        Button("Edit Gateways…", systemImage: "gearshape") {
            #if os(macOS)
            openSettings()
            #else
            router?.sheet = .settings
            #endif
        }
    }

    /// "Connected · Bot Mode" for this window's gateway; the address for the others.
    private func subtitle(for bot: BotConfiguration) -> String {
        guard bot.id == workspace.id else { return bot.displayAddress }
        let state: String = switch workspace.connection {
        case .online: String(localized: "Connected")
        case .connecting, .idle: String(localized: "Connecting…")
        case .failed: String(localized: "Offline")
        }
        return bot.backend == nil ? state : String(localized: "\(state) · Bot Mode")
    }
}

#if os(iOS)
/// iPhone's list screen: the gateway as the large title, the connection under it (from AX1 up the
/// list's first row says it instead, `ConnectionStatusPlacement`), the gateway menu
/// leading the top bar, search in the bottom bar, and the unread count on the back button of what
/// is pushed over it (`docs/design-to-swiftui.md` §6).
private struct CompactListChrome: ViewModifier {
    @Bindable var workspace: BotWorkspace
    let isCompact: Bool
    let statusPlacement: ConnectionStatusPlacement
    let prompt: String
    var searchFocused: FocusState<Bool>.Binding

    func body(content: Content) -> some View {
        if isCompact {
            content
                .navigationTitle(workspace.bot.name)
                .navigationBarTitleDisplayMode(.large)
                // The system draws the subtitle on one line, so at the accessibility sizes it would
                // stop mid-word: it stays empty there and the list's first row says it in full.
                .navigationSubtitle(statusPlacement.showsSubtitle ? ConnectionStatus(workspace).line : "")
                // A large title shows no menu mark and opens nothing until it collapses, so the
                // switcher is a button of its own; the collapsed title opens the same menu.
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { GatewayToolbarMenu(workspace: workspace) }
                }
                .toolbarTitleMenu { GatewayMenuContent(workspace: workspace) }
                .searchable(text: $workspace.searchText, prompt: prompt)
                .searchFocused(searchFocused)
                .background {
                    BackButtonCount(count: workspace.unread.unreadElsewhere)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                    GatewayMenuHint(gateway: workspace.bot.name)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        } else {
            content
        }
    }
}

/// iPhone's gateway switcher: a system toolbar menu with the `server.rack` symbol, so it shows at
/// rest as a glass button and keeps its size at the largest text sizes. It holds the same menu as
/// the iPad and Mac header, and with one gateway shows it checked above Add, Pair and Manage.
private struct GatewayToolbarMenu: View {
    let workspace: BotWorkspace

    var body: some View {
        Menu {
            GatewayMenuContent(workspace: workspace)
        } label: {
            Label(workspace.bot.name, systemImage: "server.rack")
        }
        .accessibilityLabel(Text("Gateway, \(workspace.bot.name)"))
        .accessibilityIdentifier("sidebar.gatewayMenu")
    }
}

/// The system back button over a pushed chat counts the unread chats it goes back to
/// (`docs/design-to-swiftui.md` §6), as Mail and Messages do. SwiftUI has no say over the back
/// button's title, so this sets it on the list's own navigation item; the button stays the
/// system's, with its swipe. With nothing unread it shows the chevron alone.
private struct BackButtonCount: UIViewControllerRepresentable {
    let count: Int

    func makeUIViewController(context: Context) -> Probe { Probe() }

    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.count = count
        probe.apply()
    }

    final class Probe: UIViewController {
        var count = 0

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        func apply() {
            guard let item = navigationScreen?.navigationItem else { return }
            if count > 0 {
                let title = count.formatted()
                guard item.backBarButtonItem?.title != title else { return }
                let button = UIBarButtonItem(title: title, style: .plain, target: nil, action: nil)
                button.accessibilityLabel = String(localized: "Back, \(count) unread")
                item.backBarButtonItem = button
                item.backButtonDisplayMode = .default
            } else if item.backBarButtonItem != nil || item.backButtonDisplayMode != .minimal {
                item.backBarButtonItem = nil
                item.backButtonDisplayMode = .minimal
            }
        }
    }
}

/// VoiceOver's hint for the gateway menu. SwiftUI hands a toolbar menu's label and identifier to
/// its bar button but drops its hint (and its help text), and clears one set on the bar button
/// item, so this sets it on the button the navigation bar draws, found by the menu's identifier.
/// The bar builds that button again whenever SwiftUI hands it new items, so the hint goes back on
/// each time, once the bar has laid the new button out.
private struct GatewayMenuHint: UIViewControllerRepresentable {
    /// Unused by the probe itself: a new gateway is what makes SwiftUI hand the bar new items, and
    /// passing it here runs `updateUIViewController` then, so the hint goes back on.
    let gateway: String

    func makeUIViewController(context: Context) -> Probe { Probe() }

    func updateUIViewController(_ probe: Probe, context: Context) {
        probe.applySoon()
    }

    final class Probe: UIViewController {
        private weak var observedItem: UINavigationItem?
        private var itemsObservation: NSKeyValueObservation?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applySoon()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            applySoon()
        }

        func applySoon() {
            Task { @MainActor [weak self] in self?.apply() }
        }

        private func apply() {
            guard let screen = navigationScreen, let bar = screen.navigationController?.navigationBar else { return }
            // On a cold launch the probe joins the hierarchy before its screen joins the navigation
            // controller, so the items are watched from the first time the screen's item is found.
            if observedItem !== screen.navigationItem {
                observedItem = screen.navigationItem
                itemsObservation = screen.navigationItem.observe(\.leadingItemGroups) { [weak self] _, _ in
                    Task { @MainActor in self?.applySoon() }
                }
            }
            bar.layoutIfNeeded()
            guard let button = bar.descendant(identified: "sidebar.gatewayMenu") else {
                #if DEBUG
                // No UI test can read a hint, so a bar that no longer carries the menu's identifier
                // on the button it draws shows up here, rather than as VoiceOver going quiet. A chat
                // pushed over the list takes the bar, and the menu with it, so that isn't counted.
                if bar.topItem === screen.navigationItem {
                    Logger(subsystem: "co.caffeinatedcode.hermes", category: "sidebar")
                        .debug("The gateway menu's bar button wasn't found; its VoiceOver hint is missing")
                }
                #endif
                return
            }
            button.accessibilityHint = String(localized: "Switches gateways, or adds or pairs one.")
        }
    }
}

private extension UIViewController {
    /// The screen the navigation controller holds: the first ancestor, or self, whose parent it is.
    var navigationScreen: UIViewController? {
        var screen: UIViewController? = self
        while let current = screen, !(current.parent is UINavigationController) {
            screen = current.parent
        }
        return screen
    }
}

private extension UIView {
    func descendant(identified identifier: String) -> UIView? {
        if accessibilityIdentifier == identifier { return self }
        for subview in subviews {
            if let match = subview.descendant(identified: identifier) { return match }
        }
        return nil
    }
}
#endif

/// A gateway's avatar as an image, for menus (which only draw images and symbols). Drawn with
/// Core Graphics: rendering a SwiftUI view while SwiftUI builds the menu wedges the display.
private struct GatewayAvatarImage: View {
    let bot: BotConfiguration
    let scale: CGFloat

    var body: some View {
        GatewayAvatarRasterizer.image(for: BotAccent(rawValue: bot.accent) ?? .graphite, scale: scale)
    }
}

enum GatewayAvatarRasterizer {
    private static var cache: [String: Image] = [:]

    static func image(for accent: BotAccent, size: CGFloat = 22, scale: CGFloat) -> Image {
        let key = "\(accent.rawValue)-\(scale)"
        if let cached = cache[key] { return cached }
        let image = draw(accent, size: size, scale: scale)
        cache[key] = image
        return image
    }

    private static func paint(_ context: CGContext, accent: BotAccent, size: CGFloat, top: CGColor, bottom: CGColor, flipped: Bool) {
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        context.addEllipse(in: rect)
        context.clip()
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bottom] as CFArray, locations: [0, 1]) {
            let start = CGPoint(x: size / 2, y: flipped ? size : 0)
            let end = CGPoint(x: size / 2, y: flipped ? 0 : size)
            context.drawLinearGradient(gradient, start: start, end: end, options: [])
        }
        let wing = size * 0.56
        var transform = flipped
            ? CGAffineTransform(translationX: 0, y: size).scaledBy(x: 1, y: -1)
            : .identity
        if let path = HermesMarkPath.path(in: CGRect(x: (size - wing) / 2, y: (size - wing) / 2, width: wing, height: wing)).copy(using: &transform) {
            context.addPath(path)
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fillPath()
    }

    private static func draw(_ accent: BotAccent, size: CGFloat, scale: CGFloat) -> Image {
        #if os(macOS)
        // Drawn now, into a bitmap: an NSImage drawing handler runs whenever and on whatever
        // thread the image is drawn (menus draw off main), and this one is main-actor code.
        let pixels = max(1, Int((size * max(scale, 2)).rounded()))
        guard let context = CGContext(
            data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return Image(systemName: "circle.fill") }
        context.scaleBy(x: CGFloat(pixels) / size, y: CGFloat(pixels) / size)
        paint(context, accent: accent, size: size,
              top: NSColor(accent.color).cgColor, bottom: NSColor(accent.deep).cgColor, flipped: true)
        guard let cgImage = context.makeImage() else { return Image(systemName: "circle.fill") }
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: size, height: size)))
        #else
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { context in
            paint(context.cgContext, accent: accent, size: size,
                  top: UIColor(accent.color).cgColor, bottom: UIColor(accent.deep).cgColor, flipped: false)
        }
        return Image(uiImage: image.withRenderingMode(.alwaysOriginal))
        #endif
    }
}

/// How the gateway (and in Bots mode, Bot Mode) is doing: a status dot and one line. The iPad and
/// Mac sidebar footer shows it, and iPhone's chat list at the accessibility sizes. While the app
/// waits to look again it counts down to that moment (`docs/errors.md` §5.3).
struct ConnectionStatusLabel: View {
    let workspace: BotWorkspace

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    // The Mac's footer line is `.subheadline` (11 pt there, `.footnote` is 10), as the priority
    // notice above it (`docs/setup.md` §4.17); iPhone and iPad keep `.footnote`.
    #if os(macOS)
    private static let font = Font.subheadline
    /// How far the middle of the line sits above its baseline (0.355 em of SF at 11 pt), so the
    /// dot centres on the first line when the line wraps.
    @ScaledMetric(relativeTo: .subheadline) private var firstLineMiddle: CGFloat = 3.9
    #else
    private static let font = Font.footnote
    /// How far the middle of a footnote line sits above its baseline (0.355 em of SF at 13 pt), so
    /// the dot centres on the first line when the line wraps.
    @ScaledMetric(relativeTo: .footnote) private var firstLineMiddle: CGFloat = 4.6
    #endif

    var body: some View {
        // Only a failed gateway that will look again redraws every second; every other state
        // stays still, so an idle sidebar doesn't wake the CPU.
        if let retryAt = workspace.retryAt, workspace.connection.isFailed {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                label(ConnectionStatus(workspace, countingTo: retryAt, now: context.date))
            }
        } else {
            label(ConnectionStatus(workspace))
        }
    }

    private func label(_ status: ConnectionStatus) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // The line wraps between words rather than stopping at "Connecte…", with the
                // larger dot beside its first line, not the middle of the block
                // (`docs/design-to-swiftui.md` §6). The guide may run off the main actor, so it
                // takes the offset as a value.
                let middle = firstLineMiddle
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    StatusDot(color: status.color, size: 11)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + middle }
                    Text(status.line)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                // A long status ("Can't reach · trying again in 8 s") takes a second line rather
                // than cutting off the countdown at the sidebar's default width (`docs/errors.md`
                // §5.3). Digits keep one width, so the count doesn't shift the words every second.
                let middle = firstLineMiddle
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    StatusDot(color: status.color)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + middle }
                    Text(status.line)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .lineLimit(2)
            }
        }
        .font(Self.font)
        .foregroundStyle(Theme.secondaryText)
        .accessibilityElement(children: .combine)
    }
}

/// How the gateway (and in Bots mode, Bot Mode) is doing, said two ways from one mapping: the
/// sidebar's one line, and Settings' short word with a detail for the address line. A failure
/// says which it is (`docs/errors.md` §5.3): offline, can't reach while the app retries, or what
/// the person needs to do.
struct ConnectionStatus {
    let color: Color
    /// The sidebar's line.
    let line: String
    /// Settings' short word beside the dot.
    let title: String
    /// What Settings adds to the address line: the version, or why it's slow.
    let detail: String?

    /// `countingTo` is when the app looks again, for a place that redraws every second.
    init(_ workspace: BotWorkspace, countingTo retryAt: Date? = nil, now: Date = .now) {
        if workspace.sidebarMode == .bots, let roster = workspace.roster {
            self.init(roster: roster, botName: workspace.bot.name)
        } else {
            self.init(gateway: workspace, countingTo: retryAt, now: now)
        }
    }

    private init(color: Color, line: String, title: String, detail: String? = nil) {
        self.color = color
        self.line = line
        self.title = title
        self.detail = detail
    }

    private init(_ words: StatusWords) {
        let color = switch words.tone {
        case .offline: Theme.placeholderText
        case .retrying: Theme.caution
        case .needsYou: Theme.warning
        case .down: Theme.danger
        }
        self.init(color: color, line: words.line, title: words.title, detail: words.detail)
    }

    private init(gateway workspace: BotWorkspace, countingTo retryAt: Date?, now: Date) {
        switch workspace.connection {
        case .online where workspace.isBusy:
            // Its Mac is overloaded: everything still works, only slowly.
            self.init(color: Theme.caution, line: String(localized: "Connected · busy, replies are slow"),
                      title: String(localized: "Busy"), detail: String(localized: "replies are slow"))
        case .online(let version):
            // Bot Mode is down while chats work: the line says so in every sidebar mode.
            if workspace.bot.backend != nil, workspace.roster?.state.problem != nil {
                self.init(color: Theme.success, line: String(localized: "Connected · Bots offline"),
                          title: String(localized: "Connected"), detail: String(localized: "Bots offline"))
            } else {
                self.init(online: version)
            }
        case .connecting where workspace.isBusy:
            self.init(color: Theme.caution, line: String(localized: "Waiting for a busy Mac…"),
                      title: String(localized: "Waiting…"), detail: String(localized: "its Mac is busy"))
        case .connecting, .idle:
            self.init(color: Theme.placeholderText, line: String(localized: "Connecting…"), title: String(localized: "Connecting…"))
        case .failed:
            let seconds = retryAt.map { Int($0.timeIntervalSince(now).rounded(.up)) }
            self.init(StatusWords.gateway(workspace.problem, retrying: workspace.retryAt != nil, seconds: seconds))
        }
    }

    private init(roster: BotRoster, botName: String) {
        switch roster.state {
        case .online where roster.isBusy:
            self.init(color: Theme.caution, line: String(localized: "\(botName) is busy · Bots are slow"),
                      title: String(localized: "Busy"), detail: String(localized: "Bots are slow"))
        case .online(let version):
            self.init(online: version)
        case .connecting, .idle:
            if roster.isBusy {
                self.init(color: Theme.caution, line: String(localized: "\(botName) is busy · Bots will catch up"),
                          title: String(localized: "Busy"), detail: String(localized: "Bots will catch up"))
            } else {
                let title = roster.hasLoaded ? String(localized: "Reconnecting…") : String(localized: "Connecting…")
                self.init(color: Theme.placeholderText, line: title, title: title)
            }
        case .signInRequired(let problem), .failed(let problem):
            self.init(StatusWords.botMode(problem))
        }
    }

    private init(online version: String?) {
        self.init(color: Theme.success,
                  line: version.map { String(localized: "Connected · Hermes \($0)") } ?? String(localized: "Connected"),
                  title: String(localized: "Connected"),
                  detail: version.map { String(localized: "Hermes \($0)") })
    }
}

/// The search field at the top of the sidebar (iPad, Mac).
struct SearchField: View {
    @Binding var text: String
    var prompt = String(localized: "Search chats")
    /// Bumped to put the field in focus (⌥⌘F, Show All Results).
    var focusRequest = 0

    #if !os(macOS)
    @FocusState private var focused: Bool
    #endif

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.tertiaryText)
            #if os(macOS)
            MacSearchField(text: $text, prompt: prompt, focusRequest: focusRequest)
            #else
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .focused($focused)
                .onChange(of: focusRequest) { focused = true }
                .onKeyPress(.escape) {
                    guard !text.isEmpty else { return .ignored }
                    text = ""
                    return .handled
                }
            #endif
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.tertiaryText)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        #if os(macOS)
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .frame(minHeight: 28)
        .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        #else
        .font(.body)
        .padding(.horizontal, 12)
        .frame(minHeight: 40)
        .background(Theme.controlFill, in: Capsule())
        #endif
    }
}
