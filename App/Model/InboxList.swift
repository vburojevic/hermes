import Foundation
import HermesKit

/// The filters over the chat list and the Bots list (`filterChip`, `docs/inbox.md` §5).
extension InboxFilter {
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .unread: String(localized: "Unread")
        case .needsYou: String(localized: "Needs You")
        case .running: String(localized: "Running")
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray"
        case .unread: "envelope"
        case .needsYou: "hand.raised"
        case .running: "clock"
        }
    }
}

extension BotProfile {
    /// Search over the Bots list: a Bot's name, handle or role.
    func matchesInboxQuery(_ query: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query)
            || handle.localizedCaseInsensitiveContains(query)
            || (role?.localizedCaseInsensitiveContains(query) ?? false)
    }
}

/// Show's choices, as the filter menu names them (`inboxFilterMenu`, `docs/inbox.md` §5).
extension InboxShow {
    var title: String {
        switch self {
        case .thisApp: String(localized: "This App")
        case .all: String(localized: "All Chats")
        case .otherPlatforms: String(localized: "Other Platforms")
        case .scheduled: String(localized: "Scheduled Tasks")
        }
    }

    /// Each launch starts with this app's chats. `-HERMES_INBOX_SHOW all|otherPlatforms|scheduled`
    /// starts with another choice, for screenshots.
    static var atLaunch: InboxShow {
        #if DEBUG
        UserDefaults.standard.string(forKey: "HERMES_INBOX_SHOW").flatMap(InboxShow.init(rawValue:)) ?? .thisApp
        #else
        .thisApp
        #endif
    }
}

extension InboxFilter {
    /// The Bots list starts unfiltered. `-HERMES_BOTS_FILTER unread|needsYou|running` starts it
    /// filtered, for screenshots.
    static var botsAtLaunch: InboxFilter {
        #if DEBUG
        UserDefaults.standard.string(forKey: "HERMES_BOTS_FILTER").flatMap(InboxFilter.init(rawValue:)) ?? .all
        #else
        .all
        #endif
    }
}

extension BotWorkspace {
    /// The chats in the list: pinned first, then by activity, newest first; no date sections
    /// (`docs/inbox.md` §2). Show picks where they come from, this app's by default
    /// (`docs/inbox.md` §5). In the whole list (This App or All Chats, no Only), chats in a project
    /// stay in the project (pinned ones show here too); a narrower list covers every chat it holds.
    /// Scheduled runs are in it only under Scheduled Tasks (`ScheduledRuns`).
    var inboxSessions: [HermesSession] {
        let projects = projects!
        let held = allSessions.filter(shows)
        let shown = showsProjects
            ? held.filter { $0.pinned || !projects.isScoped($0) }
            : held.filter { matches(inboxFilter, key: $0.stableID) }
        let ordered = RowTime.ordered(shown, pinned: \.pinned) { self.rowTime($0) }
        // New chats whose first message waits for the gateway, under the pinned ones (`docs/chat.md` §4).
        // They are this app's, so they show wherever this app's chats do.
        guard inboxFilter == .all, inboxShow.includes(.thisApp), !waitingChats.isEmpty else { return ordered }
        let waiting = WaitingChat.rows(waitingChats, listed: Set(sessions.map(\.stableID)))
        let pinned = ordered.prefix { $0.pinned }.count
        return Array(ordered[..<pinned]) + waiting + ordered[pinned...]
    }

    /// A chat's time on its row and in the order (`RowTime`, `docs/inbox.md` §2): its last line's
    /// message, standing at its activity only while a turn runs in it.
    /// A project chat's time, by the same rule.
    func rowTime(_ row: ProjectSessionRow) -> Date? {
        let key = row.stableID
        return RowTime.of(line: unread.lastLines[key], live: activity.line(for: key)?.isLive == true,
                          activity: row.lastActive, created: row.startedAt)
    }

    func rowTime(_ session: HermesSession) -> Date? {
        let key = session.stableID
        return RowTime.of(line: unread.lastLines[key], live: activity.line(for: key)?.isLive == true,
                          activity: session.lastActive, created: session.startedAt)
    }

    /// Whether Show holds a chat (`docs/inbox.md` §5).
    func shows(_ session: HermesSession) -> Bool {
        inboxShow.shows(session)
    }

    /// The list is whole: this app's chats or all of them, nothing narrowed to a state. Only then
    /// do projects keep their chats in the Projects section.
    var showsProjects: Bool {
        inboxFilter == .all && (inboxShow == .thisApp || inboxShow == .all)
    }

    /// Show holds no chat at all, projects' and new ones' included, while the gateway has some: the
    /// Show empty state (`caughtUpThisApp`…). With no chats at all, "No chats yet" says so instead.
    var showHoldsNothing: Bool {
        !allSessions.isEmpty && !hasMoreSessions && !allSessions.contains(where: shows)
            && (waitingChats.isEmpty || !inboxShow.includes(.thisApp))
    }

    func matches(_ filter: InboxFilter, key: String) -> Bool {
        // A row answered inline stays under Needs You until its result has shown.
        if filter == .needsYou, inlineAnswers[key] != nil { return true }
        return filter.matches(unread: unread.badge(for: key).isUnread, activity: activity.line(for: key))
    }

    /// The Bots tab filters its Bots and group chats instead of chats (`docs/inbox.md` §5).
    var filtersBots: Bool { sidebarMode == .bots && roster != nil }

    /// The filter the visible tab uses. Each tab keeps its own; Show belongs to Chats only.
    var sidebarFilter: InboxFilter {
        get { filtersBots ? botInboxFilter : inboxFilter }
        set {
            if filtersBots { botInboxFilter = newValue } else { inboxFilter = newValue }
        }
    }

    func matches(_ filter: InboxFilter, room: GroupRoom) -> Bool {
        guard let roster else { return false }
        return filter.matches(unread: unread.badge(for: UnreadStore.groupKey(room.id)).isUnread,
                              needsYou: roster.groupRooms.summary(for: room.id).needsYou,
                              running: !roster.groupRooms.workingMembers(room.id).isEmpty)
    }

    /// A Bot's background worker counts as Running, though its chat shows no live turn.
    func matches(_ filter: InboxFilter, bot: BotProfile) -> Bool {
        let key = UnreadStore.botKey(bot.name)
        // A row answered inline stays under Needs You until its result has shown.
        if filter == .needsYou, inlineAnswers[key] != nil { return true }
        if filter.matches(unread: unread.badge(for: key).isUnread, activity: activity.line(for: key),
                          runningElsewhere: roster?.isBusy(bot.name) == true) { return true }
        // A Bot whose other chat matches shows, once (`docs/bots-groups-skills.md` §1.2b).
        return filter != .all && !matchingChats(of: bot.name, filter: filter, query: "").isEmpty
    }

    /// A Bot's other chats a filter and a search keep, newest first.
    func matchingChats(of name: String, filter: InboxFilter, query: String) -> [BotOtherChat] {
        guard let roster else { return [] }
        return (roster.otherChats[name] ?? []).filter { chat in
            guard chat.matches(query) else { return false }
            guard filter != .all else { return true }
            let state = roster.chatState(name, chat)
            return filter.matches(unread: state.unread.isUnread, needsYou: state.needsYou, running: state.running)
        }
    }

    /// A Bot a search finds by its name or by one of its other chats.
    func botMatches(_ bot: BotProfile, query: String) -> Bool {
        bot.matchesInboxQuery(query) || (!query.isEmpty && !matchingChats(of: bot.name, filter: .all, query: query).isEmpty)
    }

    /// The Bots the Bots filter shows. Hidden Bots show only under All.
    var inboxBots: [BotProfile] {
        roster?.visibleBots.filter { matches(botInboxFilter, bot: $0) } ?? []
    }

    var inboxGroups: [GroupRoom] {
        roster?.groupRooms.rooms.filter { matches(botInboxFilter, room: $0) } ?? []
    }

    /// The filter menu's counts for the visible tab.
    func sidebarCount(for filter: InboxFilter) -> Int {
        guard filtersBots, let roster else { return count(for: filter) }
        return roster.visibleBots.filter { matches(filter, bot: $0) }.count
            + roster.groupRooms.rooms.filter { matches(filter, room: $0) }.count
    }

    /// Mark All as Read's keys for the visible tab.
    var sidebarUnreadKeys: [String] {
        guard filtersBots, let roster else { return unreadChatKeys }
        let keys = roster.visibleBots.map { UnreadStore.botKey($0.name) }
            + roster.groupRooms.rooms.map { UnreadStore.groupKey($0.id) }
        return keys.filter { unread.badge(for: $0).isUnread }
    }

    /// How many of the chats Show holds a filter would show.
    func count(for filter: InboxFilter) -> Int {
        allSessions.reduce(0) { shows($1) && matches(filter, key: $1.stableID) ? $0 + 1 : $0 }
    }

    /// The unread chats Show holds, for Mark All as Read.
    var unreadChatKeys: [String] {
        allSessions.filter(shows).map(\.stableID).filter { unread.badge(for: $0).isUnread }
    }

    /// ⌥⌘↓ / ⌥⌘↑: the next or previous unread chat (or Bot) along the list.
    func selectAdjacentUnread(_ step: Int) {
        let order = sidebarOrder
        let unreadItems = order.filter { item in
            switch item {
            case .session(let key): unread.badge(for: key).isUnread
            case .bot(let name): unread.badge(for: UnreadStore.botKey(name)).isUnread
            case .group(let id): unread.badge(for: UnreadStore.groupKey(id)).isUnread
            default: false
            }
        }
        guard !unreadItems.isEmpty else { return }
        let current = selection.flatMap { order.firstIndex(of: $0) } ?? (step > 0 ? -1 : order.count)
        let next = step > 0
            ? unreadItems.first { order.firstIndex(of: $0)! > current } ?? unreadItems.first
            : unreadItems.last { order.firstIndex(of: $0)! < current } ?? unreadItems.last
        selection = next
    }

    /// The open chat's inbox key and whether it's unread, for ⇧⌘U.
    func toggleOpenChatRead() {
        guard let key = unread.openKey else { return }
        if unread.readMark(for: key) == .markedUnread || unread.badge(for: key).isUnread {
            unread.markRead(key)
        } else {
            unread.markUnread(key)
            // Marked unread: it reads as new next time; the chat stays open meanwhile.
        }
    }
}

/// An answer sent from a Needs You row (`docs/inbox.md` §5a), kept while its result shows.
struct InlineAnswer: Equatable {
    enum Pick: Hashable {
        case approval(ApprovalChoice)
        case chip(RequestDock.Chip)
    }

    /// What the row showed when the person tapped, checked again before Try Again.
    let panel: InboxRequestActions.Panel
    let pick: Pick
    /// Moves on only from what Hermes said about the answer, never on a timer.
    var phase: InlineAnswerPhase
    /// The waiting item the answer went to, to notice it coming back.
    let itemID: String
    /// The chat's banner before sending: Try Again clears only the one the failure added.
    let bannerBefore: Problem?
    /// Each tap's own; a report about an earlier tap is ignored.
    let generation = UUID()
}

extension BotWorkspace {
    /// How long an answer's result stays on the row before it leaves the filtered list.
    private static let inlineResultStays = Duration.seconds(2)

    /// Sends a Needs You row's answer by the request's id, after checking that what waits is
    /// still exactly what the row showed and hasn't run out of time. A changed request sends
    /// nothing and the row says so. The row says Sent only once Hermes has the answer
    /// (`docs/inbox.md` §5a).
    func answerInline(_ key: String, in conversation: ConversationModel, seen: InboxRequestActions.Panel,
                      pick: InlineAnswer.Pick) {
        let current = conversation.waitingItems.first
        guard InboxRequestActions.stillAnswerable(seen, current: current), let current else {
            markInlineChanged(key, seen: seen, pick: pick, current: current)
            return
        }
        let answer = InlineAnswer(panel: seen, pick: pick, phase: .sending, itemID: current.id,
                                  bannerBefore: conversation.banner)
        let generation = answer.generation
        // Set before sending: a report can come back before `respond` returns.
        inlineAnswers[key] = answer
        inlineTasks[key]?.cancel()
        inlineTasks[key] = nil
        let reported: @MainActor (AnswerOutcome) -> Void = { [weak self] outcome in
            self?.settleInline(key, generation: generation, outcome: outcome)
        }
        switch (seen, pick) {
        case (.approval(let approval, let choices), .approval(let choice)) where choices.contains(choice):
            conversation.respond(to: approval, with: choice, reported: reported)
        case (.question(let request, let chips), .chip(let chip)) where chips.contains(chip):
            guard let result = RequestDock.pickedAnswer(chip, to: request) else {
                inlineAnswers[key] = nil
                return
            }
            conversation.answer(request, with: result, receipt: String(localized: "Answered · \(chip.label)"),
                                reported: reported)
        default:
            inlineAnswers[key] = nil
        }
    }

    /// Try Again after a failed answer: the same pick, if the same request still waits.
    func retryInline(_ key: String, in conversation: ConversationModel) {
        guard let answer = inlineAnswers[key], answer.phase == .failed else { return }
        // The chat's banner is the failure this retries; a new one would be the retry's own.
        if conversation.banner != nil, conversation.banner != answer.bannerBefore { conversation.banner = nil }
        answerInline(key, in: conversation, seen: answer.panel, pick: answer.pick)
    }

    /// A failed answer whose request went away (answered in the chat, or Hermes stopped waiting)
    /// has nothing left to retry, so the row lets go of it.
    func checkInline(_ key: String, in conversation: ConversationModel) {
        guard let answer = inlineAnswers[key], answer.phase == .failed || answer.phase == .changed,
              !conversation.waitingItems.contains(where: { $0.id == answer.itemID }) else { return }
        forgetInline(key)
    }

    /// Forgets the row's answer: it was folded, opened or cleared.
    func forgetInline(_ key: String) {
        inlineTasks[key]?.cancel()
        inlineTasks[key] = nil
        inlineAnswers[key] = nil
    }

    private func settleInline(_ key: String, generation: UUID, outcome: AnswerOutcome) {
        guard var answer = inlineAnswers[key], answer.generation == generation else { return }
        // Waiting on this device for Bot Mode: the chat's receipt says so, and the row lets go.
        if outcome == .queued, answer.phase == .sending {
            forgetInline(key)
            return
        }
        answer.phase = answer.phase.after(outcome)
        inlineAnswers[key] = answer
        guard answer.phase.settlesRequest, answer.phase != .sending else { return }
        // The result shows for a moment, then the row leaves the filtered list.
        inlineTasks[key] = Task { [weak self] in
            try? await Task.sleep(for: Self.inlineResultStays)
            guard !Task.isCancelled, let self, self.inlineAnswers[key]?.generation == generation else { return }
            self.inlineTasks[key] = nil
            self.inlineAnswers[key] = nil
        }
    }

    /// A refused tap: the row says the request changed, unless nothing waits any more or it ran
    /// out of time, which the row shows on its own.
    private func markInlineChanged(_ key: String, seen: InboxRequestActions.Panel, pick: InlineAnswer.Pick,
                                   current: WaitingItem?) {
        var expired = false
        if case .chatOnly(.expired)? = current.flatMap({ InboxRequestActions.panel(for: $0, loaded: true) }) { expired = true }
        inlineTasks[key]?.cancel()
        inlineTasks[key] = nil
        guard let current, !expired else {
            inlineAnswers[key] = nil
            return
        }
        inlineAnswers[key] = InlineAnswer(panel: seen, pick: pick, phase: .changed, itemID: current.id, bannerBefore: nil)
    }
}
