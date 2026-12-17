import HermesKit
import HermesPush
import SwiftUI

/// A chat in the list, two lines (`chatRow` and its variants, `docs/inbox.md` §2): the title and
/// the time, then the last message or what's happening, then what's new.
struct ChatInboxRow: View {
    let session: HermesSession
    let workspace: BotWorkspace

    var body: some View {
        let key = session.stableID
        // The row reads its own chat's slots, so a badge, a last line or a step in another chat
        // never redraws it (`docs/inbox.md` §1).
        let row = workspace.unread.slot(for: key)
        let activity = workspace.activity.slot(for: key)
        // A new chat whose first message waits says so, in still words: Hermes isn't working on it.
        let waiting = workspace.waitingNote(forKey: key)
        // What the chat does, not a reply's newest words: those redraw only the line below.
        let state = waiting == nil ? activity.state : nil
        // The open chat is read as it's shown, but only while Hermes is in front: left open behind
        // other apps, its news shows here as it does on the badge. A running turn shows no count
        // until it ends.
        let running = state.map { $0.isLive && !$0.needsYou } ?? false
        let badge: UnreadBadge = running || row.isReading ? .none : row.badge
        let muted = row.isMuted
        // The open chat's draft is in its composer; the others' show on their row. The open one's
        // isn't read at all, so typing doesn't redraw its row.
        let draft = row.isOpen ? nil
            : RowDraft.shown(workspace.loadedConversation(forKey: key).flatMap { $0.hasDraftText ? $0.draft : nil }, key: key, open: nil)
        let lastLine = row.lastLine
        let strong = badge.isUnread || (state?.isLive ?? false)
        let date = workspace.rowTime(session)
        InboxRowLayout(
            title: session.displayTitle,
            date: date,
            strong: strong,
            live: InboxRowChrome.showsRail(for: state),
            muted: muted,
            pinned: session.pinned,
            badge: badge,
            needsYou: state?.needsYou ?? false
        ) {
            if let waiting {
                RowPreview(prefix: nil, text: waiting, bright: false)
            } else if state != nil {
                SlotActivityLineView(slot: activity)
            } else if let draft {
                RowPreview(prefix: String(localized: "Draft:"), prefixIsInk: true, text: LastLine.flatten(draft), bright: false)
            } else if let lastLine {
                RowPreview(lastLine, bright: badge.isUnread)
            } else {
                RowPreview(prefix: nil, text: session.listPreview ?? "", bright: badge.isUnread)
                    .onAppear { workspace.unread.needsLastLine(session) }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.spoken(title: session.displayTitle, badge: badge, muted: muted, pinned: session.pinned, line: state,
                                        date: date, preview: waiting ?? lastLine?.text ?? session.listPreview))
    }

    /// "Release notes for 1.3, 3 unread, 14:21, 23 merged PRs" (`docs/inbox.md` §6).
    static func spoken(title: String, badge: UnreadBadge, muted: Bool, pinned: Bool, line: ActivityLine?, date: Date?, preview: String?) -> String {
        var parts = [title]
        if muted { parts.append(String(localized: "muted")) }
        switch badge {
        case .count(let count): parts.append(count == 1 ? String(localized: "1 unread") : String(localized: "\(UnreadCounter.label(count)) unread"))
        case .dot: parts.append(String(localized: "marked unread"))
        case .none: break
        }
        if pinned { parts.append(String(localized: "pinned")) }
        if let line {
            parts.append(line.spoken)
        } else {
            if let date { parts.append(InboxTimeText.spoken(date)) }
            if let preview, !preview.isEmpty { parts.append(LastLine.flatten(preview)) }
        }
        return parts.joined(separator: ", ")
    }
}

/// A Bot in the list (`botInboxRow` and its variants): its face in the mood of what it's doing,
/// the name, then the same second line and marks as a chat.
struct BotInboxRow: View {
    let roster: BotRoster
    let bot: BotProfile
    let workspace: BotWorkspace

    var body: some View {
        let bot = roster.botSlot(bot.name).profile ?? bot
        let key = UnreadStore.botKey(bot.name)
        let row = workspace.unread.slot(for: key)
        let activity = workspace.activity.slot(for: key)
        #if DEBUG
        let _ = BotRenderProbe.noteRow(bot.name)
        #endif
        // A Bot backed out of on iPhone stays selected but isn't open, and one left open while
        // Hermes is away isn't being read: either way its news shows.
        let badge: UnreadBadge = row.isReading ? .none : row.badge
        let muted = row.isMuted
        // What the Bot does, not a reply's newest words: the face and the marks don't move with them.
        let state = activity.state
        // Its chat's unsent words show on its row once another chat is open, as a chat's do.
        let draft = row.isOpen ? nil
            : RowDraft.shown(roster.botConversations[bot.name].flatMap { $0.hasDraftText ? $0.draft : nil }, key: key, open: nil)
        let lastLine = row.lastLine
        // The Bot's other chats roll into its row: the face works while any runs, their unread
        // adds up, the hand shows for any that needs you, the time is the newest
        // (`docs/bots-groups-skills.md` §1.2b).
        let rollup = roster.chats(of: bot.name).isEmpty ? nil : roster.chatsRollup(
            bot.name,
            botChat: BotChatState(needsYou: state?.needsYou ?? false, running: state?.isLive ?? false, unread: badge, muted: muted),
            botChatTime: roster.rowTime(for: bot)
        )
        let lead = state == nil ? rollup?.lead : nil
        let leadSlot = lead.map { workspace.activity.slot(for: BotChats.key(bot.name, chatID: $0.id)) }
        let leadState = leadSlot?.state
        let needsYou = rollup?.needsYou ?? (state?.needsYou ?? false)
        let shownBadge = rollup?.unread ?? badge
        let date = rollup?.time ?? roster.rowTime(for: bot)
        let mood = ActivityLine.faceMood(for: state ?? leadState, justReplied: activity.justReplied, muted: muted,
                                         otherwise: roster.faceMood(for: bot.name))
        HStack(spacing: 12) {
            BotFace(appearance: roster.appearance(for: bot), size: InboxMetrics.faceSize, mood: mood, needsYou: needsYou)
                .equatable()
                .opacity(bot.meta.isHidden ? 0.75 : 1)
            InboxRowLayout(
                title: bot.title,
                date: date,
                strong: true,
                emphasizeTime: shownBadge.isUnread || (state?.isLive ?? false) || (rollup?.running ?? false),
                live: false,
                routine: { if case .routine = state { true } else { false } }(),
                muted: muted,
                pinned: bot.meta.isPinned,
                badge: shownBadge,
                needsYou: needsYou
            ) {
                if state != nil {
                    SlotActivityLineView(slot: activity)
                } else if let lead, let leadSlot, leadState != nil {
                    // "<chat title> · <what it's doing>" for the chat that needs you, else the running one.
                    HStack(spacing: 0) {
                        Text("\(lead.displayTitle) · ")
                            .font(InboxMetrics.lineFont)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .layoutPriority(-1)
                        SlotActivityLineView(slot: leadSlot)
                    }
                } else if let draft {
                    RowPreview(prefix: String(localized: "Draft:"), prefixIsInk: true, text: LastLine.flatten(draft), bright: false)
                } else if let lastLine {
                    RowPreview(lastLine, bright: badge.isUnread)
                } else {
                    RowPreview(prefix: nil, text: bot.preview ?? bot.role ?? String(localized: "Say hi to \(bot.title)"), bright: badge.isUnread)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ChatInboxRow.spoken(title: bot.title, badge: shownBadge, muted: muted, pinned: bot.meta.isPinned, line: state ?? leadState,
                                                date: date, preview: lastLine?.text ?? bot.preview))
    }
}

/// A group chat (`groupInboxRow`): the members' faces (who's working in front), who's doing
/// what, a mention and the count.
struct GroupInboxRow: View, Equatable {
    let id: String
    let name: String
    let members: [GroupRoom.Member]
    let roster: BotRoster
    let workspace: BotWorkspace

    /// Each roster poll parses every room afresh, and a room's revision, newest event and
    /// `updated_at` move with its log, so the row keeps only the parts of its room it shows and
    /// reads the time from its own box: a poll that changed nothing it shows leaves it alone
    /// (`docs/inbox.md` §2).
    init(room: GroupRoom, roster: BotRoster, workspace: BotWorkspace) {
        id = room.id
        name = room.name
        members = room.members
        self.roster = roster
        self.workspace = workspace
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.roster === rhs.roster && lhs.workspace === rhs.workspace
            && lhs.id == rhs.id && lhs.name == rhs.name && lhs.members == rhs.members
    }

    var body: some View {
        let key = UnreadStore.groupKey(id)
        let row = workspace.unread.slot(for: key)
        // A group chat backed out of on iPhone stays selected but isn't open, and one left open
        // while Hermes is away isn't being read: either way its news shows.
        let badge: UnreadBadge = row.isReading ? .none : row.badge
        let muted = row.isMuted
        // The room's own box: news in another room leaves this row alone.
        let slot = roster.groupRooms.rowSlot(id)
        let preview = slot.preview(members: members)
        let needsYou = roster.groupRooms.needsYou(id)
        let mentioned = !row.isReading && slot.mentioned
        let working = roster.groupRooms.workingMembers(id)
        let faces = Self.faces(members: members, working: working, roster: roster)
        // The room's `updated_at` moves with every event in its log (a turn starting, a member's
        // presence), so the row reads its newest message's time (`RowTime`), and reads the room's
        // time only when it shows it: before the first message, and while a turn runs.
        let messageAt = slot.line?.at
        let activity = messageAt == nil || !working.isEmpty ? slot.activity : nil
        let date = RowTime.of(messageAt: messageAt, live: !working.isEmpty, activity: activity, created: nil)
        HStack(spacing: 12) {
            GroupAvatar(front: faces.front, back: faces.back, size: InboxMetrics.faceSize)
            InboxRowLayout(
                title: name,
                date: date,
                strong: true,
                emphasizeTime: badge.isUnread || !working.isEmpty,
                live: false,
                muted: muted,
                pinned: false,
                badge: badge,
                needsYou: needsYou,
                mentioned: mentioned
            ) {
                if !working.isEmpty {
                    ShimmerText(text: Self.workingLine(working, members: members, roster: roster), font: InboxMetrics.lineFont, tone: .row)
                } else {
                    RowPreview(prefix: nil, text: preview ?? String(localized: "\(members.count) Bots"), bright: badge.isUnread)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(ChatInboxRow.spoken(title: name, badge: badge, muted: muted, pinned: false, line: nil,
                                                date: date, preview: preview)
                            + (mentioned ? ", " + String(localized: "mentions you") : "")
                            + (needsYou ? ", " + String(localized: "waiting for your approval") : ""))
    }

    /// The member at work in front, the next behind. Each member's face is read from its own box,
    /// so a roster read that changes nothing a face shows leaves the row alone.
    private static func faces(members: [GroupRoom.Member], working: [String], roster: BotRoster) -> (front: BotAppearance?, back: BotAppearance?) {
        let ordered = working + members.map(\.memberID).filter { !working.contains($0) }
        let appearances = ordered.prefix(2).compactMap { id in
            members.first { $0.memberID == id }.flatMap { roster.memberFace(named: $0.profile).appearance }
        }
        return (appearances.first, appearances.count > 1 ? appearances[1] : nil)
    }

    /// "Ada is working…", "Ada and Ops are working…".
    private static func workingLine(_ working: [String], members: [GroupRoom.Member], roster: BotRoster) -> String {
        let names = working.prefix(2).map { id in
            members.first { $0.memberID == id }.map { $0.displayName ?? roster.memberFace(named: $0.profile).title ?? $0.profile } ?? id
        }
        return names.count == 1 ? String(localized: "\(names[0]) is working…") : String(localized: "\(names[0]) and \(names[1]) are working…")
    }
}

// MARK: - Layout

/// Two lines: the title and the time; the second line and what's new.
struct InboxRowLayout<Line: View>: View {
    let title: String
    let date: Date?
    /// Semibold: unread, running, or a Bot's name.
    let strong: Bool
    var emphasizeTime: Bool?
    /// Hermes is working on it: the still rail in the leading padding (`chatRowLive`).
    let live: Bool
    var routine = false
    let muted: Bool
    let pinned: Bool
    let badge: UnreadBadge
    let needsYou: Bool
    var mentioned = false
    @ViewBuilder let line: Line

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: InboxMetrics.lineSpacing) {
            if dynamicTypeSize.isAccessibilitySize {
                // At the accessibility sizes the time and marks beside the title left it a word
                // or two, so they get the line under it (`docs/inbox.md` §6).
                titleText
                if hasMeta {
                    HStack(spacing: 6) { meta }
                }
            } else {
                HStack(spacing: 6) {
                    titleText
                    meta
                }
            }
            HStack(spacing: 6) {
                line
                    .frame(maxWidth: .infinity, alignment: .leading)
                RowTrailingMarks(badge: badge, muted: muted, needsYou: needsYou, mentioned: mentioned)
            }
        }
        .animation(.easeOut(duration: 0.2), value: strong)
        .frame(minHeight: InboxMetrics.rowHeight - 18)
        .overlay(alignment: .leading) {
            // In the row's leading padding, outside the text, so nothing in the row moves for it.
            if live {
                LiveRail()
                    .padding(.vertical, InboxMetrics.railTrim)
                    .offset(x: InboxMetrics.railInset - SidebarMetrics.rowPadding)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: live)
    }

    private var titleText: some View {
        Text(title)
            .font(strong ? InboxMetrics.unreadTitleFont : InboxMetrics.titleFont)
            .foregroundStyle(Theme.primaryText)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var hasMeta: Bool { routine || muted || pinned || date != nil }

    @ViewBuilder
    private var meta: some View {
        if routine { RowMark("clock") }
        if muted { RowMark("bell.slash.fill") }
        if pinned { RowMark("pin.fill") }
        if let date {
            InboxTimeText(date: date, emphasized: emphasizeTime ?? strong)
        }
    }
}

/// A row's small mark before its time (muted, pinned, routine), in tertiary ink and growing with
/// the time beside it. The chat list's rows and a project's lane rows share it.
struct RowMark: View {
    let symbol: String

    #if os(macOS)
    private let size: CGFloat = InboxMetrics.glyphSize * 0.9
    #else
    @ScaledMetric(relativeTo: .footnote) private var size: CGFloat = InboxMetrics.glyphSize * 0.9
    #endif

    init(_ symbol: String) {
        self.symbol = symbol
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size))
            .foregroundStyle(Theme.tertiaryText)
            .accessibilityHidden(true)
    }
}

/// The last message on one line: "You:" (or a Bot's name, or "Draft:") before it.
struct RowPreview: View {
    var prefix: String?
    var prefixIsInk = false
    let text: String
    let bright: Bool

    init(prefix: String?, prefixIsInk: Bool = false, text: String, bright: Bool) {
        self.prefix = prefix
        self.prefixIsInk = prefixIsInk
        self.text = text
        self.bright = bright
    }

    init(_ line: LastLine, bright: Bool) {
        switch line.speaker {
        case .hermes: prefix = nil
        case .you: prefix = String(localized: "You:")
        case .named(let name): prefix = "\(name):"
        }
        text = line.text
        self.bright = bright
    }

    var body: some View {
        HStack(spacing: 4) {
            if let prefix {
                Text(prefix)
                    .fontWeight(prefixIsInk ? .semibold : .regular)
                    .foregroundStyle(prefixIsInk ? Theme.primaryText : Theme.tertiaryText)
                    .layoutPriority(1)
            }
            Text(text)
                .foregroundStyle(bright ? Theme.primaryText : Theme.secondaryText)
        }
        .font(InboxMetrics.lineFont)
        .lineLimit(1)
        .truncationMode(.tail)
    }
}

#if DEBUG
/// Debug-only counter of `BotInboxRow` and `BotTile` body evaluations used by `MacDebugDriver`
/// to prove per-Bot redraw isolation. Inert unless explicitly enabled.
@MainActor
enum BotRenderProbe {
    static var isEnabled = false
    static var rowCounts: [String: Int] = [:]
    static var tileCounts: [String: Int] = [:]

    static func reset() {
        rowCounts = [:]
        tileCounts = [:]
    }

    static func noteRow(_ name: String) {
        guard isEnabled else { return }
        rowCounts[name, default: 0] += 1
    }

    static func noteTile(_ name: String) {
        guard isEnabled else { return }
        tileCounts[name, default: 0] += 1
    }
}
#endif
