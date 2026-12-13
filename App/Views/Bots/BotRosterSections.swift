import HermesKit
import SwiftUI

/// The Bots half of the sidebar: "Your Bots", pinned first, then by recency; hidden Bots fold
/// away under their own row (Elyx `Sidebar.sidebarBots`).
struct BotRosterSections: View {
    let roster: BotRoster
    @Bindable var workspace: BotWorkspace

    @State private var showsHidden = false
    @State private var actionError: HermesError?

    private var query: String {
        workspace.searchText.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        // A filter narrows the list to the Bots and group chats it matches; hidden Bots show only
        // under All (`docs/inbox.md` §5a).
        let filter = workspace.botInboxFilter
        let visible = workspace.inboxBots.filter { $0.matchesInboxQuery(query) }
        let hidden = filter == .all ? roster.hiddenBots.filter { $0.matchesInboxQuery(query) } : []
        Group {
            // Bots already listed stay; one quiet line above them says why they may be old.
            if let problem = roster.staleProblem {
                BotRefreshLine(roster: roster, problem: problem)
            }
            let rooms = workspace.inboxGroups.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            if !visible.isEmpty || !rooms.isEmpty {
                if filter == .all {
                    SidebarSectionTitle(title: String(localized: "Your Bots"))
                }
                ForEach(rooms) { room in
                    groupRow(room)
                }
                ForEach(visible) { bot in
                    botRow(bot)
                }
            }
            if filter != .all, visible.isEmpty, rooms.isEmpty, roster.state.isOnline {
                filteredEmpty(filter)
            }
            if !hidden.isEmpty {
                hiddenToggle(count: hidden.count)
                if showsHidden || !query.isEmpty {
                    ForEach(hidden) { bot in
                        botRow(bot)
                    }
                }
            }
        }
        .alert("Something went wrong", isPresented: errorBinding, presenting: actionError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.errorDescription ?? "")
        }
    }

    // MARK: Rows

    private func botRow(_ bot: BotProfile) -> some View {
        let item = SidebarItem.bot(bot.name)
        let key = UnreadStore.botKey(bot.name)
        let isSelected = workspace.selection == item
        let isUnread = workspace.unread.badge(for: key).isUnread
        let muted = workspace.unread.isMuted(key)
        return Group {
            if workspace.botInboxFilter == .needsYou {
                // Under Needs You a row opens what the Bot is asking (`docs/inbox.md` §5a).
                InboxRequestRow(key: key, conversation: roster.botConversations[bot.name], workspace: workspace,
                                asker: bot.title, isSelected: isSelected, openChat: { workspace.pick(item) }) {
                    BotInboxRow(roster: roster, bot: bot, workspace: workspace)
                }
            } else {
                SidebarRow(isSelected: isSelected, height: InboxMetrics.botRowHeight) {
                    workspace.pick(item)
                } label: {
                    BotInboxRow(roster: roster, bot: bot, workspace: workspace)
                }
            }
        }
        .contextMenu { BotActions(roster: roster, bot: bot, onError: { actionError = $0 }) }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button(isUnread ? "Read" : "Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") { toggleRead(key, isUnread: isUnread) }
                .tint(Theme.swipeAction)
            Button(bot.meta.isPinned ? "Unpin" : "Pin", systemImage: bot.meta.isPinned ? "pin.slash" : "pin") { togglePin(bot) }
                .tint(Theme.swipeActionQuiet)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(muted ? "Unmute" : "Mute", systemImage: muted ? "bell" : "bell.slash") { toggleMute(key, muted: muted) }
                .tint(Theme.swipeActionQuiet)
        }
        .accessibilityAction(named: isUnread ? Text("Mark as Read") : Text("Mark as Unread")) { toggleRead(key, isUnread: isUnread) }
        .accessibilityAction(named: bot.meta.isPinned ? Text("Unpin") : Text("Pin")) { togglePin(bot) }
        .accessibilityAction(named: muted ? Text("Unmute") : Text("Mute")) { toggleMute(key, muted: muted) }
    }

    private func toggleRead(_ key: String, isUnread: Bool) {
        if isUnread { workspace.unread.markRead(key) } else { workspace.unread.markUnread(key) }
    }

    private func togglePin(_ bot: BotProfile) {
        Task {
            do {
                try await roster.setPinned(bot.name, !bot.meta.isPinned)
            } catch {
                actionError = HermesError.botMode(error)
            }
        }
    }

    private func toggleMute(_ key: String, muted: Bool) {
        if muted { workspace.unread.unmute(key) } else { workspace.unread.mute(key, for: .untilTurnedOff) }
    }

    /// A group chat (`groupInboxRow`).
    private func groupRow(_ room: GroupRoom) -> some View {
        let item = SidebarItem.group(room.id)
        let key = UnreadStore.groupKey(room.id)
        let isSelected = workspace.selection == item
        let muted = workspace.unread.isMuted(key)
        return SidebarRow(isSelected: isSelected, height: InboxMetrics.botRowHeight) {
            workspace.pick(item)
        } label: {
            GroupInboxRow(room: room, roster: roster, workspace: workspace)
        }
        .contextMenu {
            if workspace.unread.badge(for: key).isUnread {
                Button("Mark as Read", systemImage: "envelope.open") { workspace.unread.markRead(key) }
            }
            MuteMenu(unread: workspace.unread, key: key)
        }
        .accessibilityAction(named: muted ? Text("Unmute") : Text("Mute")) { toggleMute(key, muted: muted) }
    }

    /// A filter that matches nothing: what it looks for, or the search that missed, and a way
    /// back to every Bot (`docs/inbox.md` §5a).
    @ViewBuilder
    private func filteredEmpty(_ filter: InboxFilter) -> some View {
        Group {
            if query.isEmpty {
                CaughtUpState(filter: filter, bots: true) { workspace.botInboxFilter = .all }
            } else {
                CaughtUpState(searchMiss: query, filter: filter) { workspace.botInboxFilter = .all }
            }
        }
        .padding(.vertical, 24)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("bots.filter.empty")
    }

    /// "Hidden · 2": folds the hidden Bots away.
    private func hiddenToggle(count: Int) -> some View {
        Button {
            withAnimation(Theme.spring) { showsHidden.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text("Hidden · \(count)")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(showsHidden ? 90 : 0))
                    .accessibilityHidden(true)
            }
            .font(SidebarMetrics.sectionFont)
            .foregroundStyle(Theme.tertiaryText)
            .padding(.top, 14)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isHeader)
        .accessibilityValue(showsHidden ? Text("Expanded") : Text("Collapsed"))
        .modifier(SidebarRowInsets())
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
    }
}

/// The actions every Bot offers, in context menus and the chat's More menu.
struct BotActions: View {
    let roster: BotRoster
    let bot: BotProfile
    var onError: (HermesError) -> Void = { _ in }

    var body: some View {
        // Read state, Pin and Mute first (`botMenu`, `docs/inbox.md` §5).
        if let unread = roster.workspace?.unread {
            let key = UnreadStore.botKey(bot.name)
            let isUnread = unread.badge(for: key).isUnread || roster.markedUnread.contains(bot.name)
            Button(isUnread ? "Mark as Read" : "Mark as Unread", systemImage: isUnread ? "envelope.open" : "envelope.badge") {
                if isUnread { unread.markRead(key) } else { unread.markUnread(key) }
            }
        }
        Button(bot.meta.isPinned ? "Unpin" : "Pin", systemImage: bot.meta.isPinned ? "pin.slash" : "pin") {
            run { try await roster.setPinned(bot.name, !bot.meta.isPinned) }
        }
        if let unread = roster.workspace?.unread {
            MuteMenu(unread: unread, key: UnreadStore.botKey(bot.name))
        }
        Divider()
        Button("Edit Bot…", systemImage: "slider.horizontal.3") {
            roster.editingBot = bot.name
        }
        Button("Routines…", systemImage: "alarm") {
            roster.routinesBot = bot.name
        }
        Button(bot.meta.isHidden ? "Show in Roster" : "Hide from Roster", systemImage: bot.meta.isHidden ? "eye" : "eye.slash") {
            run { try await roster.setHidden(bot.name, !bot.meta.isHidden) }
        }
        Button("Copy @\(bot.mentionTag)", systemImage: "at") {
            Pasteboard.copy("@\(bot.mentionTag)")
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        Task {
            do {
                try await action()
            } catch {
                onError(HermesError.botMode(error))
            }
        }
    }
}

/// Why Bot Mode isn't available right now, over a Bot's chat: the banner names it and offers
/// its one fix, and Details opens the card with what Hermes checked (`docs/errors.md` §7.2).
struct BotModeProblem: View {
    let roster: BotRoster
    let problem: Problem

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var opened = false

    var body: some View {
        ProblemHost(problem: problem, make: { problem in
            roster.problemPresenter(for: problem) { action in
                if let workspace = roster.workspace {
                    router?.perform(action, for: workspace, botMode: true)
                }
            }
        }) { presenter in
            ProblemBanner(presenter: presenter) { opened = true }
                .sheet(isPresented: $opened) {
                    // Done (and Escape on Mac, where a sheet has no other way out) closes it.
                    NavigationStack {
                        ScrollView {
                            ProblemCard(presenter: presenter).padding(20)
                        }
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { opened = false }
                                    .keyboardShortcut(.cancelAction)
                            }
                        }
                    }
                    #if os(macOS)
                    .frame(minWidth: 480, minHeight: 420)
                    #endif
                    .presentationDetents([.large])
                }
        }
        .padding(.vertical, 4)
    }
}

/// The quiet line above Bots already listed when Bot Mode can't refresh them: the Bots stay, the
/// line says why they may be old, and Retry reads them again (`docs/errors.md` §7.2
/// `bot.refreshSilent`, `bot.loadedHidden`).
struct BotRefreshLine: View {
    let roster: BotRoster
    let problem: Problem

    var body: some View {
        HStack(spacing: 8) {
            Text(Problem.botRefreshLine(problem))
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(Problem.Action.retry.title) {
                Task { await roster.reconnectNow() }
            }
            .font(.footnote.weight(.semibold))
            .cardButton()
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
