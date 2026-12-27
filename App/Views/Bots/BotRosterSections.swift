import HermesKit
import SwiftUI

/// The Bots half of the sidebar: "Your Bots", pinned first, then by recency, or the sections the
/// Bots are in; hidden Bots fold away under their own row (Elyx `Sidebar.sidebarBots`,
/// `sidebarBotsSections`; `docs/bots-groups-skills.md` §1.2a).
struct BotRosterSections: View {
    let roster: BotRoster
    @Bindable var workspace: BotWorkspace

    @State private var showsHidden = false
    @State private var actionError: HermesError?
    @State private var arrivalStore = PairingArrivalStore.shared

    private var query: String {
        workspace.searchText.trimmingCharacters(in: .whitespaces)
    }

    var body: some View {
        // A filter narrows the list to the Bots and group chats it matches; hidden Bots show only
        // under All (`docs/inbox.md` §5a).
        let filter = workspace.botInboxFilter
        let visible = workspace.inboxBots.filter { workspace.botMatches($0, query: query) }
        let rooms = workspace.inboxGroups.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        // Sections or one flat list is decided on the whole roster, so headings don't come and go
        // while a search or filter narrows it (`docs/bots-groups-skills.md` §1.2a).
        let groups = roster.sections.groups(rooms: rooms, bots: visible, meta: \.meta)
        Group {
            // Bots already listed stay; one quiet line above them says why they may be old.
            if let problem = roster.staleProblem {
                BotRefreshLine(roster: roster, problem: problem)
            }
            if !arrivalStore.isBotsHomeVisible,
               case .offscreenBanner(let target, _) = arrivalStore.outcome(for: workspace.id) {
                PairingArrivalOffscreenBanner(
                    bot: target,
                    appearance: .forArrivalBot(target, in: roster),
                    gatewayName: arrivalStore.activeGatewayName.isEmpty ? workspace.bot.name : arrivalStore.activeGatewayName,
                    showBot: {
                        arrivalStore.skip(gatewayID: workspace.id)
                        workspace.sidebarMode = .bots
                        workspace.pick(.bot(target.id))
                    }
                )
                .padding(.vertical, 4)
                .modifier(SidebarRowInsets())
            }
            ForEach(groups, id: \.section.foldKey) { group in
                section(group, filter: filter)
            }
            if filter != .all, visible.isEmpty, rooms.isEmpty, roster.isOnline {
                filteredEmpty(filter)
            }
            if filter == .all {
                HiddenBotRows(roster: roster, workspace: workspace, query: query, showsRows: showsHidden) { count in
                    hiddenToggle(count: count)
                } row: { bot in
                    botRow(bot)
                    otherChats(bot)
                }
            }
        }
        .alert("Something went wrong", isPresented: errorBinding, presenting: actionError) { _ in
            Button("OK", role: .cancel) {}
        } message: { error in
            Text(error.errorDescription ?? "")
        }
    }

    // MARK: Sections

    /// "Your Bots" over the flat list, or a section's heading that folds it (`rosterSectionHeader`).
    @ViewBuilder
    private func section(_ group: RosterGroup<BotProfile, GroupRoom>, filter: InboxFilter) -> some View {
        let folded = roster.folds.isFolded(group.section, query: query, filter: filter)
        if group.section.folds {
            RosterSectionHeading(
                section: group.section,
                count: group.count,
                folded: folded,
                rollup: folded ? rollup(group) : RosterRollup([])
            ) { fold in
                withAnimation(Theme.spring) { roster.setFolded(group.section, fold) }
            }
        } else if filter == .all {
            SidebarSectionTitle(title: String(localized: "Your Bots"))
        }
        if !folded {
            ForEach(group.rooms) { room in
                groupRow(room)
            }
            ForEach(group.bots) { bot in
                botRow(bot)
                otherChats(bot)
            }
        }
    }

    /// What a folded section hides, read the way its rows show it (`BotInboxRow`, `GroupInboxRow`).
    private func rollup(_ group: RosterGroup<BotProfile, GroupRoom>) -> RosterRollup {
        let unread = workspace.unread
        // The chat being read, as the rows count it: one left open while Hermes is away counts.
        let open = unread.readingKey
        func row(_ key: String, needsYou: Bool) -> RosterRollup.Row {
            RosterRollup.Row(needsYou: needsYou, badge: BadgeScope.rowBadge(unread.badge(for: key), key: key, open: open), muted: unread.isMuted(key))
        }
        let rooms = group.rooms.map { row(UnreadStore.groupKey($0.id), needsYou: roster.groupRooms.needsYou($0.id)) }
        let bots = group.bots.map { bot in
            let key = UnreadStore.botKey(bot.name)
            return row(key, needsYou: workspace.activity.state(for: key)?.needsYou ?? false)
        }
        return RosterRollup(rooms + bots)
    }

    // MARK: Rows

    /// A Bot's other chats under its row, folded or open (`docs/bots-groups-skills.md` §1.2b).
    private func otherChats(_ bot: BotProfile) -> some View {
        BotOtherChatRows(roster: roster, bot: bot, workspace: workspace, query: query) { actionError = $0 }
    }

    private func botRow(_ bot: BotProfile) -> some View {
        BotRowItem(roster: roster, bot: bot, workspace: workspace, actionError: $actionError)
    }

    /// A group chat (`groupInboxRow`).
    private func groupRow(_ room: GroupRoom) -> some View {
        GroupRowItem(room: room, roster: roster, workspace: workspace)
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

/// One Bot's sidebar row wrapper: observes only this Bot's selection, `RowSlot` (badge and mute),
/// and `BotSlot`, so changing another Bot never invalidates this row or `BotRosterSections`.
private struct BotRowItem: View {
    let roster: BotRoster
    let bot: BotProfile
    let workspace: BotWorkspace
    @Binding var actionError: HermesError?

    var body: some View {
        let bot = roster.botSlot(bot.name).profile ?? bot
        let item = SidebarItem.bot(bot.name)
        let key = UnreadStore.botKey(bot.name)
        let row = workspace.unread.slot(for: key)
        let isSelected = workspace.selected.isSelected(item)
        let isUnread = row.badge.isUnread
        let muted = row.isMuted
        let isArrivalHighlighted = !PairingArrivalStore.shared.isBotsHomeVisible
            && PairingArrivalStore.shared.isHighlighted(bot.id, in: workspace.id)
        Group {
            if workspace.botInboxFilter == .needsYou {
                // Under Needs You a row opens what the Bot is asking (`docs/inbox.md` §5a).
                InboxRequestRow(key: key, conversation: roster.botConversations[bot.name], workspace: workspace,
                                asker: bot.title, isSelected: isSelected, openChat: { workspace.pick(item) }) {
                    BotInboxRow(roster: roster, bot: bot, workspace: workspace)
                }
            } else {
                SidebarRow(isSelected: isSelected, height: InboxMetrics.botRowHeight) {
                    if isArrivalHighlighted {
                        PairingArrivalStore.shared.skip(gatewayID: workspace.id)
                    }
                    workspace.pick(item)
                } label: {
                    BotInboxRow(roster: roster, bot: bot, workspace: workspace)
                }
            }
        }
        .overlay {
            if isArrivalHighlighted {
                RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                    .strokeBorder(Theme.ink, lineWidth: 1.5)
                    .allowsHitTesting(false)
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
        #if os(macOS)
        // Right Arrow opens a Bot's other chats under it, Left Arrow folds them (§1.2b).
        .onKeyPress(.rightArrow) { foldChats(of: bot.name, open: true) }
        .onKeyPress(.leftArrow) { foldChats(of: bot.name, open: false) }
        #endif
    }

    #if os(macOS)
    private func foldChats(of name: String, open: Bool) -> KeyPress.Result {
        guard !roster.chats(of: name).isEmpty, roster.chatFolds.isOpen(name, narrowed: false) != open else { return .ignored }
        withAnimation(Theme.spring) { roster.chatFolds.setOpen(name, open) }
        return .handled
    }
    #endif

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
}

/// One group chat's sidebar row wrapper: observes only its own selection and `RowSlot`.
private struct GroupRowItem: View {
    let room: GroupRoom
    let roster: BotRoster
    let workspace: BotWorkspace

    var body: some View {
        let item = SidebarItem.group(room.id)
        let key = UnreadStore.groupKey(room.id)
        let row = workspace.unread.slot(for: key)
        let isSelected = workspace.selected.isSelected(item)
        let muted = row.isMuted
        SidebarRow(isSelected: isSelected, height: InboxMetrics.botRowHeight) {
            workspace.pick(item)
        } label: {
            GroupInboxRow(room: room, roster: roster, workspace: workspace)
        }
        .contextMenu {
            if workspace.unread.slot(for: key).badge.isUnread {
                Button("Mark as Read", systemImage: "envelope.open") { workspace.unread.markRead(key) }
            }
            MuteMenu(unread: workspace.unread, key: key)
        }
        .accessibilityAction(named: muted ? Text("Unmute") : Text("Mute")) {
            if muted { workspace.unread.unmute(key) } else { workspace.unread.mute(key, for: .untilTurnedOff) }
        }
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
/// Its words are a Bot chat's (`Problem.inBotChat`), after Check Again too.
struct BotModeProblem: View {
    let roster: BotRoster
    let problem: Problem

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var opened = false

    var body: some View {
        ProblemHost(problem: problem.inBotChat(), make: { problem in
            roster.problemPresenter(for: problem, wording: { $0.inBotChat() }) { action in
                if let workspace = roster.workspace {
                    router?.perform(action, for: workspace, botMode: true)
                }
            }
        }) { presenter in
            ProblemBanner(presenter: presenter) { opened = true }
                .problemSheet(isPresented: $opened, presenter: presenter)
        }
        .padding(.vertical, 4)
    }
}

/// The quiet line above Bots already listed when Bot Mode can't refresh them: the Bots stay and
/// the line says why they may be old (`docs/errors.md` §7.2 `bot.refreshSilent`,
/// `bot.loadedHidden`). Retry reads them again; when only the person can fix it, the button is that
/// fix, and the line opens the card with why, the steps and Check Again.
struct BotRefreshLine: View {
    let roster: BotRoster
    let problem: Problem

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var opened = false
    /// The card's fix, waiting for the card to close: one sheet can't open over another's.
    @State private var picked: Problem.Action?

    var body: some View {
        let action = problem.botRefreshAction
        Group {
            if action == .retry {
                line { words } button: { retry(action) }
            } else {
                ProblemHost(problem: problem, make: presenter) { presenter in
                    line {
                        details
                    } button: {
                        if action == .checkAgain {
                            retry(action)
                        } else {
                            Button(action.title) { presenter.perform(action) }
                        }
                    }
                    .problemSheet(isPresented: $opened, presenter: presenter) {
                        if let picked { perform(picked) }
                        picked = nil
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func line(@ViewBuilder words: () -> some View, @ViewBuilder button: () -> some View) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            words()
            button()
                .font(.footnote.weight(.semibold))
                .cardButton()
                .controlSize(.small)
        }
    }

    private var words: some View {
        Text(Problem.botRefreshLine(problem))
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var details: some View {
        Button { opened = true } label: {
            VStack(alignment: .leading, spacing: 2) {
                words
                Text("Details")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(Problem.botRefreshLine(problem)))
        .accessibilityHint(Text("Shows what Hermes checked and how to fix it"))
        .accessibilityInputLabels([Text("Details")])
    }

    private func retry(_ action: Problem.Action) -> some View {
        Button(action.title) {
            Task { await roster.reconnectNow() }
        }
    }

    private func presenter(for problem: Problem) -> ProblemPresenter {
        roster.problemPresenter(for: problem.withCheckAgain(), checksSignIn: true, wording: { $0.withCheckAgain() }) { action in
            if opened {
                picked = action
                opened = false
            } else {
                perform(action)
            }
        }
    }

    private func perform(_ action: Problem.Action) {
        guard let workspace = roster.workspace else { return }
        router?.perform(action, for: workspace, botMode: true)
    }
}

/// A section's heading in the sidebar roster: its name and "· N", what it hides when folded,
/// and the chevron that folds it (`rosterSectionHeader`, `docs/bots-groups-skills.md` §1.2a).
/// It never shimmers: what a Bot is doing shows on its row.
struct RosterSectionHeading: View {
    let section: RosterSection
    let count: Int
    let folded: Bool
    let rollup: RosterRollup
    let setFolded: (Bool) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    #if !os(macOS)
    @ScaledMetric(relativeTo: .footnote) private var scaledHand: CGFloat = 20
    @ScaledMetric(relativeTo: .footnote) private var scaledGlyph: CGFloat = 12
    @ScaledMetric(relativeTo: .footnote) private var scaledChevron: CGFloat = 11
    /// The footnote's line, so the marks sit beside the first line when the name wraps.
    @ScaledMetric(relativeTo: .footnote) private var firstLineHeight: CGFloat = 18
    #endif

    var body: some View {
        Button {
            setFolded(!folded)
        } label: {
            label
                .font(SidebarMetrics.sectionFont)
                .foregroundStyle(Theme.tertiaryText)
                .padding(.top, Self.topPadding)
                .padding(.bottom, Self.bottomPadding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SidebarRowInsets())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(section.title), \(Self.spokenCount(section, count))"))
        .accessibilityValue(Text(verbatim: spokenValue))
        .accessibilityAddTraits([.isHeader, .isButton])
        #if os(macOS)
        .onKeyPress(.leftArrow) {
            guard !folded else { return .ignored }
            setFolded(true)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard folded else { return .ignored }
            setFolded(false)
            return .handled
        }
        #endif
    }

    /// One line; from AX1 up the name and count wrap under each other's width, and the marks
    /// and chevron keep to the first line.
    @ViewBuilder
    private var label: some View {
        if typeSize.isAccessibilitySize {
            HStack(alignment: .top, spacing: 4) {
                Text(verbatim: "\(section.title) · \(count)")
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                marks.frame(minHeight: firstLineHeight)
            }
        } else {
            HStack(spacing: 4) {
                Text(section.title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: "· \(count)")
                    .lineLimit(1)
                    .fixedSize()
                    .layoutPriority(1)
                Spacer(minLength: 4)
                marks
            }
        }
    }

    /// The hand, then the number, each only when there is something to show, then the chevron.
    private var marks: some View {
        HStack(spacing: 4) {
            if folded, rollup.needsYou {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: glyphSize, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: handSize, height: handSize)
                    .background(Theme.warning, in: Circle())
            }
            if folded, rollup.unread > 0 {
                Text(UnreadCounter.label(rollup.unread))
                    .font(badgeFont)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(Theme.inkForeground)
                    .padding(.horizontal, handSize * 0.3)
                    .frame(minWidth: handSize, minHeight: handSize)
                    .background(Theme.ink, in: Capsule())
            }
            Image(systemName: "chevron.right")
                .font(.system(size: chevronSize, weight: .semibold))
                .rotationEffect(.degrees(folded ? 0 : 90))
        }
        .fixedSize()
    }

    private var spokenValue: String {
        let state = folded ? String(localized: "Collapsed") : String(localized: "Expanded")
        guard folded else { return state }
        var parts: [String] = []
        if rollup.needsYou { parts.append(String(localized: "Needs you")) }
        if rollup.unread > 0 { parts.append(String(localized: "\(rollup.unread) unread")) }
        parts.append(state)
        return parts.joined(separator: ", ")
    }

    static func spokenCount(_ section: RosterSection, _ count: Int) -> String {
        if section == .groupChats {
            return String(AttributedString(localized: "^[\(count) chat](inflect: true)").characters)
        }
        return String(AttributedString(localized: "^[\(count) Bot](inflect: true)").characters)
    }

    #if os(macOS)
    private static let topPadding: CGFloat = 12
    private static let bottomPadding: CGFloat = 4
    private var handSize: CGFloat { 16 }
    private var glyphSize: CGFloat { 9 }
    private var chevronSize: CGFloat { 9 }
    private var badgeFont: Font { .system(size: 10, weight: .semibold) }
    private var firstLineHeight: CGFloat { 14 }
    #else
    private static let topPadding: CGFloat = 14
    private static let bottomPadding: CGFloat = 6
    private var handSize: CGFloat { min(scaledHand, 40) }
    private var glyphSize: CGFloat { min(scaledGlyph, 22) }
    private var chevronSize: CGFloat { min(scaledChevron, 22) }
    private var badgeFont: Font { InboxMetrics.badgeFont }
    #endif
}

extension RosterSection {
    /// The heading's words (`docs/bots-groups-skills.md` §1.2a).
    var title: String {
        switch self {
        case .yourBots: String(localized: "Your Bots")
        case .groupChats: String(localized: "Group chats")
        case .named(_, let name): name
        case .other: String(localized: "Other Bots")
        }
    }
}

// MARK: - A Bot's other chats

/// Under a Bot's row: "4 more chats", folded by default, and once open the chats newest first,
/// Show N More and New Chat (`docs/bots-groups-skills.md` §1.2b). A filter or search opens it with
/// only the chats it matches.
struct BotOtherChatRows: View {
    let roster: BotRoster
    let bot: BotProfile
    @Bindable var workspace: BotWorkspace
    let query: String
    var onError: (HermesError) -> Void = { _ in }

    @State private var showsAll = false

    var body: some View {
        let filter = workspace.botInboxFilter
        let narrowed = filter != .all || !query.isEmpty
        let chats = narrowed ? workspace.matchingChats(of: bot.name, filter: filter, query: query) : roster.chats(of: bot.name)
        let isOpen = roster.chatFolds.isOpen(bot.name, narrowed: narrowed && !chats.isEmpty)
        if !chats.isEmpty {
            if !narrowed {
                foldRow(count: chats.count, isOpen: isOpen)
            }
            if isOpen {
                let shown = BotChats.openRows(chats, showAll: showsAll || narrowed)
                ForEach(shown.rows) { chat in
                    BotOtherChatRow(roster: roster, bot: bot, chat: chat, workspace: workspace, onError: onError)
                }
                if shown.more > 0 {
                    plainRow(String(localized: "Show \(shown.more) More"), systemImage: "ellipsis", id: "more") {
                        withAnimation(Theme.spring) { showsAll = true }
                    }
                }
                if !narrowed {
                    plainRow(String(localized: "New Chat"), systemImage: "plus", id: "new") {
                        workspace.startChat(with: bot.name)
                    }
                }
            }
        }
    }

    /// "4 more chats": still words, and a chevron that turns as it opens.
    private func foldRow(count: Int, isOpen: Bool) -> some View {
        let words = BotChats.foldedLine(count: count) ?? ""
        return Button {
            withAnimation(Theme.spring) {
                roster.chatFolds.toggle(bot.name)
                if !roster.chatFolds.isOpen(bot.name, narrowed: false) { showsAll = false }
            }
        } label: {
            HStack(spacing: 6) {
                Text(words)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
            }
            .font(InboxMetrics.lineFont)
            .foregroundStyle(Theme.secondaryText)
            .padding(.leading, BotOtherChatRow.indent)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(words))
        .accessibilityValue(isOpen ? Text("expanded") : Text("collapsed"))
        .accessibilityIdentifier("bots.chats.fold.\(bot.name)")
        .modifier(SidebarRowInsets())
    }

    private func plainRow(_ title: String, systemImage: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(BotChatLinkLabelStyle())
                .font(InboxMetrics.lineFont)
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, BotOtherChatRow.indent)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("bots.chats.\(id).\(bot.name)")
        .modifier(SidebarRowInsets())
    }
}

/// A small glyph before the words, tinted like them.
private struct BotChatLinkLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.caption.weight(.semibold))
            configuration.title
        }
    }
}

/// One of a Bot's other chats (`botChatRow`): the title and time, then the preview or what it's
/// doing; the still rail while it runs, the hand when it needs you, a bold title when unread.
struct BotOtherChatRow: View {
    let roster: BotRoster
    let bot: BotProfile
    let chat: BotOtherChat
    @Bindable var workspace: BotWorkspace
    var onError: (HermesError) -> Void = { _ in }

    /// Under the Bot's name, past its face.
    static let indent: CGFloat = InboxMetrics.faceSize + 12

    var body: some View {
        let item = SidebarItem.botChat(bot.name, chat.id)
        let key = BotChats.key(bot.name, chatID: chat.id)
        // What the chat does, not a reply's newest words: those redraw only its line.
        let activity = workspace.activity.slot(for: key)
        let line = activity.state
        let state = roster.chatState(bot.name, chat)
        let badge = state.running ? .none : state.unread
        SidebarRow(isSelected: workspace.selected.isSelected(item), height: InboxMetrics.rowHeight) {
            workspace.pick(item)
        } label: {
            InboxRowLayout(
                title: chat.displayTitle,
                date: chat.time,
                strong: badge.isUnread,
                emphasizeTime: badge.isUnread,
                live: InboxRowChrome.showsRail(for: line),
                muted: false,
                pinned: false,
                badge: badge,
                needsYou: state.needsYou
            ) {
                if line != nil {
                    SlotActivityLineView(slot: activity)
                } else {
                    RowPreview(prefix: nil, text: chat.preview ?? "", bright: badge.isUnread)
                }
            }
            .padding(.leading, Self.indent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(Self.spoken(chat: chat, bot: bot.title, line: line, badge: badge)))
        .accessibilityIdentifier("bots.chat.\(chat.id)")
        .contextMenu {
            BotChatActions(roster: roster, botName: bot.name, chat: chat, running: state.running, onError: onError)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button("Read", systemImage: "envelope.open") { roster.markChatRead(key) }
                .tint(Theme.swipeAction)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Archive", systemImage: "archivebox") {
                Task {
                    do { try await roster.archiveChat(bot.name, id: chat.id) } catch { onError(HermesError.botMode(error)) }
                }
            }
            .tint(Theme.swipeActionQuiet)
        }
    }

    /// "KV cache papers, Research Buddy, running, Reading a page" (`docs/bots-groups-skills.md` §1.2b).
    static func spoken(chat: BotOtherChat, bot: String, line: ActivityLine?, badge: UnreadBadge) -> String {
        var parts = [chat.displayTitle, bot]
        if let line {
            if line.needsYou {
                parts.append(String(localized: "needs you"))
            } else if line.isLive {
                parts.append(String(localized: "running"))
            }
            parts.append(line.spoken)
        } else {
            if badge.isUnread { parts.append(String(localized: "unread")) }
            if let time = chat.time { parts.append(InboxTimeText.spoken(time)) }
            if let preview = chat.preview, !preview.isEmpty { parts.append(LastLine.flatten(preview)) }
        }
        return parts.joined(separator: ", ")
    }
}

/// What another chat offers, on its row and in its ••• menu: Mark as Read, Rename…, Archive and
/// Delete…, which waits while the chat runs.
struct BotChatActions: View {
    let roster: BotRoster
    let botName: String
    let chat: BotOtherChat
    let running: Bool
    var onError: (HermesError) -> Void = { _ in }

    var body: some View {
        Button("Mark as Read", systemImage: "envelope.open") {
            roster.markChatRead(BotChats.key(botName, chatID: chat.id))
        }
        Button("Rename…", systemImage: "pencil") {
            roster.renamingChat = BotChatRef(bot: botName, id: chat.id, title: chat.title ?? "")
        }
        Button("Archive", systemImage: "archivebox") {
            run { try await roster.archiveChat(botName, id: chat.id) }
        }
        Button(role: .destructive) {
            roster.deletingChat = BotChatRef(bot: botName, id: chat.id, title: chat.displayTitle)
        } label: {
            Label {
                Text("Delete…")
                if running { Text("Stop the chat to delete it.") }
            } icon: {
                Image(systemName: "trash")
            }
        }
        .disabled(running)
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

/// The hidden Bots under "Hidden · N". They read the hidden list on their own: a roster read that
/// re-sorts it (a hidden Bot's news) leaves the Bot and group chat rows above them alone
/// (`docs/inbox.md` §2).
private struct HiddenBotRows<Toggle: View, Row: View>: View {
    let roster: BotRoster
    let workspace: BotWorkspace
    let query: String
    let showsRows: Bool
    @ViewBuilder let toggle: (Int) -> Toggle
    @ViewBuilder let row: (BotProfile) -> Row

    var body: some View {
        let hidden = roster.hiddenBots.filter { workspace.botMatches($0, query: query) }
        if !hidden.isEmpty {
            toggle(hidden.count)
            if showsRows || !query.isEmpty {
                ForEach(hidden) { bot in
                    row(bot)
                }
            }
        }
    }
}
