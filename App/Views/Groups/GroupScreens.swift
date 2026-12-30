import HermesKit
import SwiftUI

/// A hosted group chat (`screens/*/group-chat.elyx`, `screens/mac/groups.elyx`): the Bots take
/// turns on the person's message in rounds, and the room settles when nobody has more to add.
struct GroupChatScreen: View {
    @Bindable var chat: GroupChatModel
    let rooms: GroupRooms
    let workspace: BotWorkspace

    @State private var showsActivity = false
    @State private var showsSettings = false
    @State private var composerFocused = false
    @State private var confirmingIsolation = false
    @State private var isolationError: String?
    /// How far the room was read when it opened: the New Messages line goes after it
    /// (`docs/inbox.md` §4).
    @State private var seenAtOpen: Int?
    /// The first unseen mention of the person below, as the room opened.
    @State private var mention: (memberID: String, seq: Int)?
    /// Holds only the pill's scrolls; the room opens at its end by the initial-offset anchor. Held
    /// at the bottom edge, it was re-applied as the iPad sidebar folded and left the rows scrolled
    /// sideways by the column's margin (`docs/bots-groups-skills.md` §2).
    @State private var position = ScrollPosition(idType: String.self)
    @State private var isAtEnd = true
    @State private var showsRows = false
    @State private var lastVisibleSeq = 0
    /// Members' messages below not seen yet, with the pill's two steps (`newMessagesPill`).
    @State private var below = NewMessagesBelow()
    @State private var visibleIDs: [String] = []
    /// Taps on the pill (a light tap of haptics each).
    @State private var jumps = 0
    /// Where the top bar ends: the members menu above the composer stops there.
    @State private var ceiling: CGFloat?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PreferenceKey.groupBubbles) private var showsBubbles = false
    /// The sidebar is over the chat: the centered title steps aside so it never draws on the glass.
    @Environment(\.sidebarShowsOverChat) private var sidebarShowsOverChat

    private var roster: BotRoster? { workspace.roster }

    private func appearance(_ memberID: String) -> BotAppearance? {
        guard let roster, let member = chat.member(memberID), let bot = roster.bot(named: member.profile) else { return nil }
        return roster.appearance(for: bot)
    }

    private func name(_ memberID: String) -> String {
        guard let member = chat.member(memberID) else { return memberID }
        return roster?.bot(named: member.profile)?.title ?? member.displayName ?? member.handle
    }

    /// The room's members (and the gateway's other Bots) are face pills where they're named.
    private var references: ReferenceContext {
        var handles = Set<String>()
        for member in chat.room.members {
            handles.insert(member.handle.lowercased())
            handles.insert(member.profile.lowercased())
        }
        return ReferenceContext(workspace: workspace, catalog: workspace.slashCatalog(profile: nil), extraHandles: handles)
    }

    /// Who's still to answer this round, while the room works.
    private var waiting: [GroupRoom.Member] {
        guard chat.isWorking else { return [] }
        let states = chat.memberStates
        return chat.room.members.filter { states[$0.memberID] == nil }
    }

    /// Who thinks before their first words; while the room works and nobody has started yet,
    /// the next to answer, so there's never an empty gap. A stopped turn waits on the person
    /// (its tray), so then nobody is guessed.
    private var thinkingMembers: [String] {
        let started = chat.thinkingMemberIDs
        let next = chat.turnTray == nil ? (chat.activeMemberID ?? waiting.first?.memberID) : nil
        var members = started.isEmpty ? next.map { [$0] } ?? [] : started
        // A member whose turn waits on teammates is still at work, even between its steps.
        for member in chat.room.members where !members.contains(member.memberID) && waitingLine(member.memberID) != nil {
            members.append(member.memberID)
        }
        return members
    }

    /// "Ada is waiting on Ops", while its messages to teammates are open (`bot_delivery.list`).
    private func waitingLine(_ memberID: String) -> String? {
        BotDelivery.waitingLine(name: name(memberID), on: chat.deliveries[memberID] ?? [], targetName: chat.teammateName)
    }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            // Where the top bar ends: the members menu above the composer stops there.
            CeilingMarker(ceiling: $ceiling)
            transcript
        }
        .bottomBarClearOfFold(ceiling: ceiling) { bottomBar }
        .toolbar { toolbar }
        #if os(macOS)
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
        .navigationTitle(chat.room.name)
        .toolbarTitleDisplayMode(.inline)
        .onAppear {
            // Before opening marks it read.
            seenAtOpen = rooms.seenSeq(chat.room.id)
            mention = rooms.mentions[chat.room.id]
            chat.open()
        }
        .task { await rooms.checkTurnIsolation() }
        .alert("Couldn't Change It", isPresented: Binding(get: { isolationError != nil }, set: { if !$0 { isolationError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(isolationError ?? "")
        }
        .onDisappear { chat.close() }
        .sheet(isPresented: $showsActivity) {
            GroupActivityView(chat: chat, workspace: workspace)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showsSettings) {
            GroupSettingsSheet(chat: chat, rooms: rooms, workspace: workspace)
        }
        #if DEBUG
        // `-HERMES_GROUP_SHEET activity|settings|members` opens that sheet once the room has read
        // its log (screenshots); `members` opens Manage Members over Group Settings.
        .task {
            guard let sheet = LaunchFlags.take("HERMES_GROUP_SHEET") else { return }
            try? await Task.sleep(for: .seconds(2))
            switch sheet {
            case "activity": showsActivity = true
            case "settings", "members": showsSettings = true
            default: break
            }
        }
        #endif
    }

    // MARK: Transcript

    #if DEBUG
    private static let logsScroll = UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG")
    private static var ms: Int { Int(Date().timeIntervalSince1970 * 1000) % 100_000 }
    #endif

    /// The rows animate once the room's log has been read. Its first fill lands at once: animating
    /// a whole transcript into the lazy stack kept the scroll view at its top and blank while every
    /// row's height was re-estimated against the bottom anchor (`docs/bots-groups-skills.md` §2).
    private var rowsAnimation: Animation? { showsRows ? Theme.spring : nil }

    private var transcript: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                if chat.shownItems.isEmpty {
                    VStack(spacing: 12) {
                        MemberStack(appearances: chat.room.members.compactMap { appearance($0.memberID) }, size: 44)
                        Text(chat.room.name)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text("Each Bot replies only when it has something new to add. Mention one with @ to ask just them.")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 80)
                }
                // Worked out once, not once per message (`docs/chat.md` §3c.10).
                let fresh = newSeqs
                let dividerRowID = fresh.first.map { "e\($0)" }
                ForEach(chat.shownItems) { item in
                    VStack(alignment: .leading, spacing: 18) {
                        if item.id == dividerRowID {
                            NewMessagesDivider(count: fresh.count)
                                .transition(.opacity.animation(.easeOut(duration: 0.3)))
                        }
                        row(item)
                    }
                }
                // Whoever's thinking, before their first words (`botThinkingLine`): one line per Bot,
                // at most two, then how many more (`docs/inbox.md` §4).
                let thinking = thinkingMembers
                if !thinking.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(thinking.prefix(2), id: \.self) { member in
                            // A member waiting on teammates says on whom (`botWaitingLine`).
                            if let line = waitingLine(member) {
                                BotWaitingLine(appearance: appearance(member), text: line)
                            } else {
                                BotThinkingLine(appearance: appearance(member), name: name(member))
                            }
                        }
                        if thinking.count > 2 {
                            Text("+\(thinking.count - 2) more")
                                .font(.footnote)
                                .foregroundStyle(Theme.tertiaryText)
                                .padding(.leading, 26)
                        }
                    }
                    .id("typing")
                    .transition(.opacity)
                }
                if let refusal = chat.discardRefusal {
                    // After the last message (`groupDiscardRefused`): Hermes's words, no actions.
                    HermesRefusalCard(title: RoomTurnTray.refusedTitle, message: refusal.message, isHermesWords: true)
                        .transition(.opacity)
                }
                if let error = chat.error {
                    TurnNote(symbol: "exclamationmark.triangle", text: error, tint: Theme.warning)
                }
            }
            .scrollTargetLayout()
            .frame(maxWidth: Theme.readableWidth)
            .padding(.horizontal, 20)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .environment(\.references, references)
        .environment(\.widgetHost, chat.widgetHost)
        .task { await chat.markForWidgets() }
        .scrollPosition($position)
        #if DEBUG
        .onScrollGeometryChange(for: String.self) { g in
            guard Self.logsScroll else { return "" }
            return "off=\(Int(g.contentOffset.y)) size=\(Int(g.contentSize.height)) cont=\(Int(g.containerSize.height)) vis=\(Int(g.visibleRect.minY))-\(Int(g.visibleRect.maxY)) ins=\(Int(g.contentInsets.top))/\(Int(g.contentInsets.bottom)) w=\(Int(g.contentSize.width))/\(Int(g.containerSize.width)) ox=\(Int(g.contentOffset.x))"
        } action: { _, line in
            if !line.isEmpty { print("GROUPLOG \(Self.ms)ms geometry \(line) shown=\(chat.shownItems.count)") }
        }
        #endif
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY < 72
        } action: { _, atEnd in
            if atEnd != isAtEnd { withAnimation(Theme.snappy) { isAtEnd = atEnd } }
        }
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.4) { ids in
            let seqs = ids.compactMap { $0.hasPrefix("e") ? Int($0.dropFirst()) : nil }
            if let last = seqs.max(), last > lastVisibleSeq { lastVisibleSeq = last }
            visibleIDs = ids
            if !isAtEnd { updateBelow { $0.update(rows: pillRows, visible: ids) } }
        }
        // At the end nothing is below; leaving it, what was there is seen.
        .onChange(of: isAtEnd) { _, atEnd in
            if atEnd { updateBelow { $0.follow() } } else { updateBelow { $0.leave(rows: pillRows) } }
        }
        // Every member's message that lands below while the reader is up counts, however many
        // came in one read.
        .onChange(of: chat.shownItems) {
            guard !isAtEnd else { return }
            updateBelow { $0.update(rows: pillRows, visible: visibleIDs) }
        }
        .sensoryFeedback(.selection, trigger: below.arrivals) { old, new in new > old }
        .sensoryFeedback(.impact(weight: .light), trigger: jumps)
        .overlay(alignment: .bottom) {
            if !isAtEnd {
                JumpPillView(pill: pill, activity: chat.isWorking ? .thinking : nil, face: pillFace, action: jump)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity)
                    // Beside the iPhone Duo's fold the pill moves with the composer.
                    .clearOfFold()
                    .transition(reduceMotion ? .opacity : .offset(y: 12).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
            }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.bottom, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .animation(rowsAnimation, value: chat.shownItems)
        // After the update that brought the log, so its rows themselves land without it. Not on
        // rows existing: a message kept from the last launch shows before the log arrives.
        .onChange(of: chat.hasReadLog, initial: true) { _, hasRead in
            if hasRead { showsRows = true }
        }
    }

    // MARK: New messages (`docs/inbox.md` §4)

    /// Members' messages after where the room was read, as it opened.
    private var newSeqs: [Int] {
        guard let seenAtOpen else { return [] }
        return chat.items.compactMap { item in
            guard case .member(let id, _, _, _) = item, let seq = Int(id.dropFirst()), seq > seenAtOpen else { return nil }
            return seq
        }
    }

    /// A mention first, then what's new below, then the room at work; else the arrow.
    private var pill: JumpPill {
        let pending = mention.flatMap { $0.seq > lastVisibleSeq ? (name: name($0.memberID), rowID: "e\($0.seq)") : nil }
        return JumpPill.choose(mention: pending, newCount: below.count, firstNewRowID: below.first, isLive: chat.isWorking,
                               toEnd: below.nextTapGoesToEnd)
    }

    private var pillRows: [PillRow] { chat.shownItems.map(PillRow.init) }

    /// Changes the messages below, and the view only when they changed.
    private func updateBelow(_ change: (inout NewMessagesBelow) -> Void) {
        var next = below
        change(&next)
        if next != below { below = next }
    }

    private var pillFace: BotAppearance? {
        if case .mention = pill, let mention { return appearance(mention.memberID) }
        return nil
    }

    /// The pill: to the mention, else to the first new message, then to the end.
    private func jump() {
        jumps += 1
        if case .mention(_, let rowID) = pill {
            mention = nil
            return reveal(rowID)
        }
        var next = below
        let target = next.tap()
        below = next
        switch target {
        case .row(let rowID):
            reveal(rowID)
        case .end:
            // To the last row, not the edge: a lazy stack's edge is only an estimate.
            guard let last = chat.shownItems.last?.id else { return }
            withAnimation(reduceMotion ? nil : Theme.spring) { position.scrollTo(id: last, anchor: .bottom) }
        }
    }

    /// A row a quarter of the way down.
    private func reveal(_ rowID: String) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { position.scrollTo(id: rowID, anchor: UnitPoint(x: 0.5, y: 0.25)) }
    }

    @ViewBuilder
    private func row(_ item: RoomItem) -> some View {
        switch item {
        case .user(let id, let text, _) where chat.widgetHost != nil && WidgetAnswer.parse(text)?.mid.isEmpty == false:
            if let answer = WidgetAnswer.parse(text), !chat.widgetFacts.isRepeat(rowID: id, of: answer) { ActionBubble(answer: answer) }
        case .user(let id, let text, _):
            let parts = references.parts(of: text, leading: false)
            let pending = chat.pendingPost(rowID: id)
            VStack(alignment: .trailing, spacing: 4) {
                Group {
                    if parts.references.isEmpty {
                        Text(text).font(Theme.Typography.message)
                    } else {
                        InlineFlow(parts: parts)
                    }
                }
                    .foregroundStyle(Theme.primaryText)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    // On the blue, words and mention pills take their Dark Mode colors: white on it.
                    .environment(\.colorScheme, showsBubbles ? .dark : colorScheme)
                    .background(showsBubbles ? Theme.personBubble : Theme.surface,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous))
                if let pending, !pending.isTaken {
                    PendingSendLine(isWaiting: pending.isWaiting, gateway: workspace.bot.name)
                }
            }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 56)
                .contextMenu {
                    Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
                    if let pending, !pending.isWritten {
                        Button("Don't Send", systemImage: "xmark.circle") { chat.takeBack(pending) }
                    }
                }
                .accessibilityElement(children: .combine)
        case .member(let id, let memberID, let text, let date):
            MemberMessageRow(appearance: appearance(memberID), name: name(memberID), isLead: chat.room.members.first?.memberID == memberID, date: date, text: text,
                             tools: chat.tools[id])
        case .passed(_, let memberID):
            MemberPassedRow(appearance: appearance(memberID), name: name(memberID))
        case .failed(_, let memberID, let error):
            TurnNote(symbol: "exclamationmark.triangle", text: String(localized: "\(name(memberID)) couldn't reply · \(error)"), tint: Theme.warning)
        case .round(_, let index):
            RoundDivider(text: String(localized: "Round \(index + 1) of \(RoomTranscript.maxRounds)"))
        case .settled(_, let rounds, let bounded):
            RoundDivider(text: bounded ? String(localized: "Room paused · reached its limit") : rounds == 1 ? String(localized: "Room settled · 1 round") : String(localized: "Room settled · \(rounds) rounds"))
        case .renamed(_, let name):
            RoundDivider(text: String(localized: "Renamed to \(name)"))
        case .membersChanged(_, let joined, let left):
            // "Scout joined · Ops left" (`membersChangedDivider`).
            RoundDivider(text: RoomTranscript.membersChangedText(joined: joined, left: left))
        }
    }

    // MARK: Bottom

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let approval = chat.pendingApproval {
                ApprovalCard(approval: approval.request, asker: name(approval.memberID)) { choice in
                    chat.respond(choice, requestID: approval.requestID)
                }
                .id(approval.requestID)
                .transition(.opacity)
            }
            if rooms.turnIsolation {
                // Members' turns wait for ever while it's on (`docs/setup.md` §4.12).
                SetupNote(status: workspace.turnIsolationStatus, actionTitle: String(localized: "Turn Off…")) {
                    confirmingIsolation = true
                }
                // On the note, so on iPad and the Mac the dialog points at it.
                .turnIsolationConfirmation(isPresented: $confirmingIsolation, rooms: rooms, error: $isolationError)
                .padding(.horizontal, 6)
            }
            GroupComposer(chat: chat, roster: roster, workspace: workspace, focused: $composerFocused)
        }
        .frame(maxWidth: Theme.readableWidth + 40)
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .animation(Theme.spring, value: chat.pendingApproval)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            GroupTitle(chat: chat, roster: roster)
        }
        #if os(macOS)
        .hidden(sidebarShowsOverChat)
        #endif
        // Labels, so both join the iPhone Duo's vertical bar; a bar shows them as their symbols.
        ToolbarItem(placement: .primaryAction) {
            Button("Activity", systemImage: "person.3") { showsActivity = true }
                .help("Activity")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Group settings", systemImage: "gearshape") { showsSettings = true }
                .help("Group settings")
        }
    }
}

/// The room's avatar, name and live status in the toolbar (`groupTitle`).
private struct GroupTitle: View {
    let chat: GroupChatModel
    let roster: BotRoster?

    private var status: (String, Color) {
        if chat.pendingApproval != nil || chat.turnTray != nil { return (String(localized: "Needs you"), Theme.warning) }
        if let waiting = waitingName { return (String(localized: "\(waiting) is waiting on teammates"), Theme.tertiaryText) }
        if chat.isWorking { return (String(localized: "Round \(chat.currentRound) of \(RoomTranscript.maxRounds) · replying…"), Theme.warning) }
        return (String(localized: "\(chat.room.members.count) Bots"), Theme.secondaryText)
    }

    /// The member whose turn waits on messages it sent teammates (`bot_delivery.list`).
    private var waitingName: String? {
        guard chat.isWorking else { return nil }
        let member = chat.room.members.first { member in
            chat.deliveries[member.memberID]?.contains(where: \.isOpen) == true
                && chat.memberStates[member.memberID] != .replied && chat.memberStates[member.memberID] != .passed
        }
        return member.map { roster?.bot(named: $0.profile)?.title ?? $0.displayName ?? $0.handle }
    }

    var body: some View {
        // Three faces at most, so the room's name has space (the member count is under it).
        let faces = chat.room.members.prefix(3).compactMap { member in
            roster?.bot(named: member.profile).map { GroupFaceStack.Face(id: member.memberID, appearance: roster!.appearance(for: $0)) }
        }
        let passed = Set(chat.memberStates.filter { $0.value == .passed }.map(\.key))
        HStack(spacing: 8) {
            // Everyone looks at who's talking (`docs/bot-faces.md` §5.2).
            GroupFaceStack(faces: faces, active: chat.activeMemberID, passed: passed, handOff: chat.lastHandOff, size: 20)
            VStack(alignment: .leading, spacing: 0) {
                Text(chat.room.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                statusText
                    .font(.caption2)
                    .foregroundStyle(status.1)
                    .lineLimit(1)
                    .contentTransition(.opacity)
            }
            .layoutPriority(1)
        }
        .animation(Theme.snappy, value: status.0)
        .accessibilityElement(children: .combine)
    }

    /// A wide Mac window also says the round while a member waits on teammates.
    @ViewBuilder private var statusText: some View {
        #if os(macOS)
        if waitingName != nil {
            ViewThatFits(in: .horizontal) {
                Text(String(localized: "Round \(chat.currentRound) of \(RoomTranscript.maxRounds) · ") + status.0)
                Text(status.0)
            }
        } else {
            Text(status.0)
        }
        #else
        Text(status.0)
        #endif
    }
}

/// The group's composer: the same glass panel as a chat's, Send or Stop. `@` lists the room's
/// members; a picked one is a face pill in the text.
private struct GroupComposer: View {
    @Bindable var chat: GroupChatModel
    let roster: BotRoster?
    let workspace: BotWorkspace
    var focused: Binding<Bool>

    @AppStorage(PreferenceKey.sendWithReturn) private var sendWithReturn = true
    @State private var field = PillTextController()
    @State private var selection: String?
    @State private var dismissedQueryStart: Int?
    /// The panel's top, for the room the members menu above it has (`ComposerMenuRoom`).
    @State private var composerTop = ComposerTop()
    @State private var peek: PillPeek?
    /// Dictate and voice messages, as in any chat (`docs/voice.md` §2, §5).
    @State private var dictation = DictationController()
    @State private var recorder = VoiceRecorder()
    @State private var hold = HoldGesture()
    @State private var width: CGFloat = 360

    private var hasText: Bool { !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    #if os(macOS)
    private static let returnRetries = true
    #else
    private static let returnRetries = false
    #endif

    /// Who the stopped turn was, for Discard's question.
    private func trayMemberName(_ tray: RoomTurnTray) -> String? {
        guard let id = (tray.discard ?? tray.retry)?.memberID else { return nil }
        return chat.room.members.first { $0.memberID == id }?.name
    }

    private var context: ReferenceContext {
        var handles = Set<String>()
        for member in chat.room.members {
            handles.insert(member.handle.lowercased())
            handles.insert(member.profile.lowercased())
        }
        return ReferenceContext(workspace: workspace, catalog: nil, extraHandles: handles)
    }

    /// Members matching the `@word` being typed.
    private var members: [GroupRoom.Member] {
        guard let query = field.query, query.trigger == "@", query.range.location != dismissedQueryStart else { return [] }
        let text = query.text.lowercased()
        return chat.room.members.filter { text.isEmpty || $0.handle.lowercased().hasPrefix(text) || $0.profile.lowercased().hasPrefix(text) }
    }

    private var choices: [SlashChoice] {
        guard let roster else { return [] }
        return members.compactMap { member in
            roster.bot(named: member.profile).map { SlashChoice.bot($0, roster.appearance(for: $0)) }
        }
    }

    private func choose(_ choice: SlashChoice) {
        guard case .bot(let bot, _) = choice else { return }
        let handle = chat.room.members.first { $0.profile == bot.name }?.handle ?? bot.mentionTag
        field.insert(MessageReference(kind: .bot, value: handle))
        selection = nil
    }

    private func handleKey(_ key: ComposerKey) -> Bool {
        let choices = choices
        let current = choices.firstIndex { $0.id == selection } ?? 0
        switch key {
        case .send:
            if !choices.isEmpty {
                choose(choices[current])
                return true
            }
            guard sendWithReturn else { return false }
            if hasText {
                chat.send()
            } else if Self.returnRetries, chat.turnTray?.retry != nil {
                // The Mac's tray: Return retries, as its default button does (`macFailedTurnTray`).
                chat.retry()
            }
            return true
        case .newline, .sendNext, .modeMenu:
            return false
        case .redirect, .commandSend:
            // ⌘Return sends.
            if hasText { chat.send() }
            return true
        case .up, .down:
            guard !choices.isEmpty else { return false }
            selection = choices[min(max(0, current + (key == .up ? -1 : 1)), choices.count - 1)].id
            return true
        case .tab:
            guard !choices.isEmpty else { return false }
            choose(choices[current])
            return true
        case .escape:
            guard !choices.isEmpty, let query = field.query else { return false }
            dismissedQueryStart = query.range.location
            return true
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            if !choices.isEmpty {
                SlashMenu(
                    sections: [.init(title: String(localized: "Members"), choices: choices)],
                    selection: selection ?? choices.first?.id,
                    showsKeyHints: false,
                    composerTop: composerTop,
                    onChoose: choose
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .bottom)))
            }
            if recorder.phase == .locked || recorder.phase == .review {
                Group {
                    if recorder.phase == .locked {
                        RecorderLockedPanel(recorder: recorder, onDelete: recorder.cancel, onPause: { Task { await recorder.pause() } }, onSend: sendRecording)
                    } else {
                        RecorderReviewPanel(recorder: recorder, onDelete: recorder.cancel, onResume: { Task { await recorder.resume() } }, onSend: sendRecording)
                    }
                }
                .padding(EdgeInsets(top: 12, leading: 10, bottom: 10, trailing: 10))
                .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { composerTop.update($0) }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let tray = chat.turnTray {
                        FailedTurnBar(tray: tray, memberName: trayMemberName(tray), onRetry: chat.retry, onDiscard: chat.discard)
                            .padding(.horizontal, 10)
                            .padding(.top, 10)
                            .transition(ComposerView.rowAppears)
                    }
                    HStack(alignment: .bottom, spacing: 8) {
                        PillTextView(
                            text: $chat.draft,
                            references: $chat.draftReferences,
                            command: .constant(nil),
                            isFocused: focused,
                            placeholder: String(localized: "Message \(chat.room.name)"),
                            controller: field,
                            context: context,
                            maxHeight: 200,
                            menuOpen: !choices.isEmpty,
                            sendWithReturn: sendWithReturn,
                            onKey: handleKey,
                            onPeek: { peek = $0 }
                        )
                        .padding(.vertical, 9)
                        .popover(item: $peek, attachmentAnchor: .rect(.rect(peek?.rect ?? .zero))) { peek in
                            ReferencePreviewCard(item: peek.item, onRemove: {
                                if case .reference(let reference) = peek.item { field.remove(reference) }
                            }, onDismiss: { self.peek = nil })
                            .environment(\.references, context)
                            .presentationCompactAdaptation(.popover)
                        }
                        .opacity(hold.isHolding ? 0 : 1)
                        .overlay(alignment: .leading) {
                            if hold.isHolding, recorder.isActive {
                                RecorderHoldBar(recorder: recorder, hold: hold)
                            }
                        }
                        if dictation.isActive {
                            // Listening: the words land at the caret; tap to stop.
                            Button { finishDictation() } label: {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(Theme.inkForeground)
                                    .frame(width: 36, height: 36)
                                    .background(Theme.danger, in: Circle())
                            }
                            .buttonStyle(PressableStyle())
                            .accessibilityLabel("Stop dictating")
                        } else {
                            MicButton(
                                recorder: recorder, hold: hold, cancelDistance: width / 2,
                                onDictate: startDictation,
                                onRecord: startRecording,
                                onSend: sendRecording,
                                onCancel: recorder.cancel,
                                onLock: { recorder.lock() }
                            )
                        }
                        Button {
                            if hasText { chat.send() } else { chat.stop() }
                        } label: {
                            Image(systemName: hasText || !chat.isWorking ? "arrow.up" : "stop.fill")
                                .font(.system(size: hasText || !chat.isWorking ? 16 : 12, weight: .bold))
                                .foregroundStyle(Theme.inkForeground)
                                .frame(width: 36, height: 36)
                                .background(Circle().fill(Theme.ink))
                                .opacity(hasText || chat.isWorking ? 1 : 0.35)
                                .contentTransition(.symbolEffect(.replace))
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(!hasText && !chat.isWorking)
                        .keyboardShortcut(.return, modifiers: .command)
                        .accessibilityLabel(hasText || !chat.isWorking ? "Send" : "Stop")
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 10)
                    .padding(.vertical, 8)
                }
                .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.composer))
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { composerTop.update($0) }
            }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
        .onChange(of: dictation.transcript) {
            guard dictation.isActive else { return }
            field.updateDictation(settled: dictation.finalized, volatile: dictation.volatile)
        }
        .onChange(of: recorder.phase) { _, phase in
            if phase != .preparing, phase != .holding { hold.reset() }
        }
        .animation(Theme.snappy, value: choices.isEmpty)
        .animation(Theme.spring, value: chat.turnTray)
        .onChange(of: field.query) { _, query in
            selection = nil
            if query?.range.location != dismissedQueryStart { dismissedQueryStart = nil }
        }
        .onChange(of: choices.isEmpty, initial: true) { _, isEmpty in
            field.showsCapsule = !isEmpty
        }
    }
}

extension GroupComposer {
    private func startDictation() {
        field.beginDictation()
        dictation.contextualStrings = SpeechVocabulary.words(workspace: workspace, conversation: nil)
        dictation.locale = TalkPreferences.language
        Task { await dictation.start() }
    }

    private func finishDictation() {
        Task { field.endDictation(await dictation.finish()) }
    }

    private func startRecording() {
        if dictation.isActive { finishDictation() }
        recorder.contextualStrings = SpeechVocabulary.words(workspace: workspace, conversation: nil)
        Task { await recorder.start() }
    }

    private func sendRecording() {
        Task {
            guard let recording = await recorder.finish() else { return }
            try? FileManager.default.removeItem(at: recording.file)
            chat.sendSpoken(recording.transcript)
        }
    }
}

/// A member's turn that stopped (`failedTurnTray`, `failedTurnTrayRetryOnly`,
/// `macFailedTurnTray`), at the top of the composer like Up next: what happened, Discard where
/// Hermes offers it, which asks first (`alertDiscardTurn`), and Retry. On the Mac it's one line
/// and Return retries (`docs/bots-groups-skills.md` §2).
private struct FailedTurnBar: View {
    let tray: RoomTurnTray
    let memberName: String?
    let onRetry: () -> Void
    let onDiscard: () -> Void

    @State private var confirming = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        content
            .padding(EdgeInsets(top: 6, leading: 6, bottom: 2, trailing: 6))
            .alert(RoomTurnTray.confirmTitle(memberName: memberName ?? String(localized: "this Bot")), isPresented: $confirming) {
                Button("Cancel", role: .cancel) {}
                Button("Discard", role: .destructive, action: onDiscard)
                    #if os(macOS)
                    .keyboardShortcut(.defaultAction)
                    #endif
            } message: {
                Text(RoomTurnTray.confirmMessage)
            }
    }

    @ViewBuilder
    private var content: some View {
        #if os(macOS)
        HStack(spacing: 12) {
            message
            HStack(spacing: 8) {
                if tray.discard != nil { discardButton(fullWidth: false) }
                if tray.retry != nil {
                    retryButton(fullWidth: false)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .fixedSize()
        }
        #else
        VStack(alignment: .leading, spacing: 10) {
            message
            if typeSize.isAccessibilitySize {
                // Stacked full width, Discard above Retry, so neither label is cut.
                VStack(spacing: 8) {
                    if tray.discard != nil { discardButton(fullWidth: true) }
                    if tray.retry != nil { retryButton(fullWidth: true) }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        if tray.discard != nil { discardButton(fullWidth: false) }
                        if tray.retry != nil { retryButton(fullWidth: false) }
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        if tray.discard != nil { discardButton(fullWidth: false) }
                        if tray.retry != nil { retryButton(fullWidth: false) }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        #endif
    }

    private var message: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(tray.title)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                if let detail = tray.detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func discardButton(fullWidth: Bool) -> some View {
        Button { confirming = true } label: {
            Text("Discard")
                .font(.footnote)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        #if os(macOS)
        .buttonStyle(.bordered)
        #else
        .cardButton()
        .controlSize(.small)
        #endif
        .accessibilityLabel("Discard, asks first")
    }

    private func retryButton(fullWidth: Bool) -> some View {
        Button(action: onRetry) {
            Text("Retry")
                .font(.footnote)
                .frame(maxWidth: fullWidth ? .infinity : nil)
        }
        #if os(macOS)
        .inkDefaultButton()
        #else
        .inkFilledButton()
        .controlSize(.small)
        #endif
    }
}

/// Activity (`groupActivity`): the round, and where each Bot is in it.
private struct GroupActivityView: View {
    let chat: GroupChatModel
    let workspace: BotWorkspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    let active = chat.room.members.firstIndex { $0.memberID == chat.activeMemberID }
                    ForEach(Array(chat.room.members.enumerated()), id: \.element.id) { index, member in
                        let bot = workspace.roster?.bot(named: member.profile)
                        let deliveries = chat.deliveries[member.memberID] ?? []
                        MemberStatusRow(
                            appearance: bot.flatMap { workspace.roster?.appearance(for: $0) },
                            name: bot?.title ?? member.displayName ?? member.handle,
                            subtitle: subtitle(for: member, asked: deliveries.count),
                            status: status(for: member),
                            // Everyone looks at the member that's replying.
                            look: active.flatMap { $0 == index || chat.memberStates[member.memberID] == .passed ? nil : CGVector(dx: 0.2, dy: $0 > index ? 1 : -1) }
                        )
                        .listRowSeparator(deliveries.isEmpty ? .automatic : .hidden, edges: .bottom)
                        // What it asked its teammates, under it (`deliveryRow`).
                        ForEach(deliveries) { delivery in
                            TimelineView(.periodic(from: .now, by: delivery.look == .working ? 1 : 60)) { context in
                                DeliveryRow(
                                    delivery: delivery,
                                    appearance: workspace.roster?.bot(named: delivery.target).flatMap { workspace.roster?.appearance(for: $0) },
                                    name: chat.teammateName(delivery),
                                    now: context.date
                                )
                            }
                            .listRowInsets(EdgeInsets())
                            .listRowSeparator(.hidden, edges: .top)
                            .listRowSeparator(delivery == deliveries.last ? .automatic : .hidden, edges: .bottom)
                        }
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Round \(chat.currentRound) of \(RoomTranscript.maxRounds)")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .textCase(nil)
                        Text("Each Bot replies only when it has something new to add. Stop pauses the room.")
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                            .textCase(nil)
                    }
                    .padding(.bottom, 6)
                }
            }
            .navigationTitle("Activity")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .keepsHorizontalBar()
        }
        #if os(macOS)
        .frame(width: 380, height: 420)
        #endif
    }

    /// "Lead · @ada", then how many teammates it asked while those are listed.
    private func subtitle(for member: GroupRoom.Member, asked: Int) -> String {
        var text = (chat.room.members.first == member ? String(localized: "Lead · ") : "") + "@\(member.handle)"
        if asked > 0 { text += " · " + BotDelivery.askedText(asked) }
        return text
    }

    private func status(for member: GroupRoom.Member) -> MemberStatusRow.Status {
        let open = chat.deliveries[member.memberID]?.filter(\.isOpen).count ?? 0
        if open > 0, chat.memberStates[member.memberID] != .replied, chat.memberStates[member.memberID] != .passed {
            return .waitingOn(open)
        }
        return switch chat.memberStates[member.memberID] {
        case .replied?: .replied
        case .passed?: .passed
        case .failed?: .paused
        case .waiting?, nil:
            // The log names whose turn is running; older gateways don't, so all waiting ones reply.
            if let active = chat.activeMemberID { active == member.memberID ? .replying : .waiting } else { chat.isWorking ? .replying : .waiting }
        }
    }
}

/// New Group Chat (`newGroup`, `macNewGroup`): a name and two to six Bots.
struct NewGroupSheet: View {
    let roster: BotRoster
    let onDone: (GroupRoom?) -> Void

    @State private var name = ""
    @State private var picked: [String] = []
    @State private var isCreating = false
    @State private var error: String?

    private var bots: [BotProfile] { roster.visibleBots + roster.hiddenBots }
    private var canCreate: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty && (2...6).contains(picked.count) && !isCreating }

    var body: some View {
        NavigationStack {
            Form {
                if roster.groupRooms.turnIsolation, let workspace = roster.workspace {
                    SetupSection(workspace.turnIsolationStatus, check: { await roster.groupRooms.checkTurnIsolation() },
                                 fix: turnOffIsolation, confirm: .turnOffIsolation)
                }
                Section {
                    let faces = picked.prefix(2).compactMap { roster.bot(named: $0).map(roster.appearance(for:)) }
                    GroupAvatar(front: faces.last, back: faces.count > 1 ? faces.first : nil, size: 72)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                Section("Name") {
                    TextField("Name", text: $name, prompt: Text("Launch crew"))
                        .labelsHidden()
                }
                Section {
                    ForEach(bots) { bot in
                        MemberPickRow(
                            appearance: roster.appearance(for: bot),
                            name: bot.title,
                            handle: bot.mentionTag,
                            role: bot.role,
                            isOn: picked.contains(bot.name)
                        ) {
                            if let index = picked.firstIndex(of: bot.name) {
                                picked.remove(at: index)
                            } else if picked.count < 6 {
                                picked.append(bot.name)
                            }
                        }
                    }
                } header: {
                    Text("Members · \(picked.count) of \(bots.count)")
                } footer: {
                    if bots.count < 2 {
                        Text("A group chat needs two Bots. Make another with New Bot first.")
                    } else {
                        Text("Pick 2 to 6 Bots. Each one replies only when it has something new to add. The first one you pick leads.")
                    }
                }
                if let error {
                    Section {
                        Label(error, systemImage: "xmark.octagon.fill")
                            .foregroundStyle(Theme.danger)
                    }
                }
            }
            .formStyle(.grouped)
            .task { await roster.groupRooms.checkTurnIsolation() }
            .navigationTitle("New Group Chat")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { onDone(nil) } label: { BarItemLabel("Cancel", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isCreating {
                        Spinner()
                    } else {
                        Button(action: create) { BarItemLabel("Create", systemImage: "checkmark") }
                            .disabled(!canCreate)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(width: 480).frame(minHeight: 480, idealHeight: 600)
        #endif
    }

    private func turnOffIsolation() {
        Task {
            do {
                try await roster.groupRooms.turnOffTurnIsolation()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func create() {
        let members = picked.compactMap(roster.bot(named:))
        isCreating = true
        Task {
            defer { isCreating = false }
            do {
                let room = try await roster.groupRooms.create(name: name.trimmingCharacters(in: .whitespaces), bots: members)
                onDone(room)
            } catch {
                self.error = (error as? GatewayRPCError)?.message ?? error.localizedDescription
            }
        }
    }
}

/// Group Settings (`groupSettings`, `macGroupSettings`): name, members, Delete Group.
private struct GroupSettingsSheet: View {
    let chat: GroupChatModel
    let rooms: GroupRooms
    let workspace: BotWorkspace
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var confirmingDelete = false
    @State private var managingMembers = false
    @State private var error: String?
    #if DEBUG
    private static var openedMembers = false
    #endif

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    MemberStack(appearances: chat.room.members.compactMap { member in workspace.roster?.bot(named: member.profile).flatMap { workspace.roster?.appearance(for: $0) } }, size: 40)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
                Section {
                    TextField("Name", text: $name)
                } header: {
                    Text("Name")
                }
                Section {
                    ForEach(chat.room.members) { member in
                        let bot = workspace.roster?.bot(named: member.profile)
                        HStack(spacing: 10) {
                            if let bot, let roster = workspace.roster {
                                BotFace(appearance: roster.appearance(for: bot), size: 26)
                            }
                            Text(bot?.title ?? member.displayName ?? member.handle)
                            if chat.room.members.first == member {
                                TagLabel(title: String(localized: "Lead"))
                            } else {
                                Text("@\(member.handle)")
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                    }
                    // An older Hermes has no `groups.members.update`: the row stays, off, and the
                    // footer says how to get it (`groupSettingsOlderGateway`).
                    Button("Manage Members…") { managingMembers = true }
                        .foregroundStyle(rooms.availability.offersMembersUpdate ? Theme.primaryText : Theme.tertiaryText)
                        .disabled(!rooms.availability.offersMembersUpdate)
                } header: {
                    Text("Members · \(chat.room.members.count)")
                } footer: {
                    if rooms.availability.offersMembersUpdate {
                        Text("Renaming keeps the whole history.")
                    } else {
                        Text("Update Hermes on this gateway to change members. For now, start a new group chat.")
                    }
                }
                Section {
                    Button("Delete Group", role: .destructive) { confirmingDelete = true }
                } footer: {
                    Text("Deleting removes the room and its history for every member.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(Theme.danger) }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Group Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: save)
                }
            }
            .keepsHorizontalBar()
            .alert("Delete “\(chat.room.name)”?", isPresented: $confirmingDelete) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    Task {
                        do {
                            try await rooms.disband(chat.room)
                            workspace.selection = nil
                            dismiss()
                        } catch {
                            self.error = (error as? GatewayRPCError)?.message ?? error.localizedDescription
                        }
                    }
                }
            } message: {
                Text("The room and its history are removed for every member.")
            }
        }
        .onAppear { name = chat.room.name }
        #if DEBUG
        .task {
            // Once per launch, like the flag that opened this sheet.
            guard UserDefaults.standard.string(forKey: "HERMES_GROUP_SHEET") == "members", !Self.openedMembers else { return }
            Self.openedMembers = true
            try? await Task.sleep(for: .seconds(1))
            managingMembers = rooms.availability.offersMembersUpdate
        }
        #endif
        .sheet(isPresented: $managingMembers) {
            ManageMembersSheet(chat: chat, rooms: rooms, roster: workspace.roster)
        }
        #if os(macOS)
        .frame(width: 440).frame(minHeight: 460, idealHeight: 560)
        #endif
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != chat.room.name else {
            dismiss()
            return
        }
        Task {
            do {
                try await rooms.rename(chat.room, to: trimmed)
                dismiss()
            } catch {
                self.error = (error as? GatewayRPCError)?.message ?? error.localizedDescription
            }
        }
    }
}

/// Manage Members (`manageMembers`, `docs/bots-groups-skills.md` §2): the room's Bots and the
/// gateway's others, two to six picked. Save sends the whole roster with the room's revision; a
/// refusal shows on top and the members are read again.
private struct ManageMembersSheet: View {
    let chat: GroupChatModel
    let rooms: GroupRooms
    let roster: BotRoster?
    @Environment(\.dismiss) private var dismiss

    @State private var edit: MembersEdit?
    @State private var saving = false
    @State private var refusal: MembersRefusal?

    private var bots: [BotProfile] { (roster?.visibleBots ?? []) + (roster?.hiddenBots ?? []) }
    private var seatable: Set<String> { rooms.availability.seatableProfiles ?? [] }

    var body: some View {
        NavigationStack {
            Form {
                if let refusal {
                    Section {
                        HermesRefusalCard(title: MembersRefusal.title, message: refusal.message, isHermesWords: refusal.isHermesWords)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if chat.isBusyForMembers {
                    Section {
                        MembersBusyNote()
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                    }
                }
                if let edit {
                    Section {
                        ForEach(edit.rows) { row in
                            let bot = row.member.isPeer ? nil : roster?.bot(named: row.member.profile)
                            MemberPickRow(
                                appearance: bot.flatMap { roster?.appearance(for: $0) } ?? BotAppearance(profile: row.member.profile),
                                name: bot?.title ?? row.member.name,
                                handle: row.member.handle,
                                isOn: edit.isOn(row),
                                caption: edit.caption(row),
                                isDimmed: !edit.canToggle(row) && !edit.isOn(row),
                                isKept: row.isKept
                            ) {
                                withAnimation(Theme.snappy) { self.edit?.toggle(row) }
                            }
                        }
                    } footer: {
                        Text(edit.footer)
                            .contentTransition(.opacity)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Manage Members")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { BarItemLabel("Cancel", systemImage: "xmark") }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        Spinner()
                    } else {
                        Button(action: save) { BarItemLabel("Save", systemImage: "checkmark") }
                            .disabled(!(edit?.canSave(busy: chat.isBusyForMembers, saving: saving) ?? false))
                    }
                }
            }
        }
        .onAppear {
            if edit == nil { edit = MembersEdit(room: chat.room, bots: bots, seatable: seatable) }
        }
        #if os(macOS)
        .frame(width: 440).frame(minHeight: 460, idealHeight: 560)
        #endif
    }

    private func save() {
        guard let edit else { return }
        saving = true
        Task {
            defer { saving = false }
            guard let refused = await chat.updateMembers(edit) else {
                dismiss()
                return
            }
            withAnimation(Theme.snappy) {
                refusal = refused
                // The members (or the Bots Hermes can seat) were read again: keep what the
                // person added and cleared on top of them.
                if refused.reloadsMembers || refused.rereadsSeatable {
                    self.edit = edit.rebased(on: chat.room, bots: bots, seatable: seatable)
                }
            }
        }
    }
}

extension BotWorkspace {
    /// Group chats' setup with turn isolation on, as the rooms found it (`docs/setup.md` §4.12).
    var turnIsolationStatus: SetupStatus {
        var facts = setup.facts
        facts.botMode = .online
        facts.config = .object(["dashboard": .object(["turn_isolation": .bool(true)])])
        return GatewaySetup.groupChats(facts)
    }
}

extension SetupConfirmation {
    /// Turn Off Turn Isolation, confirmed first: isolation keeps a busy dashboard answering
    /// (`docs/setup.md` §4.12).
    static var turnOffIsolation: SetupConfirmation {
        SetupConfirmation(
            title: String(localized: "Turn off turn isolation?"),
            message: String(localized: "Bots can reply in group chats again. Turn isolation keeps the dashboard answering while Bots work, so it may freeze for a while during long turns."),
            action: String(localized: "Turn Off")
        )
    }
}

extension View {
    /// `SetupConfirmation.turnOffIsolation` for a control outside a `SetupSection`: attach it to
    /// that control, so on iPad and the Mac the dialog points at it.
    func turnIsolationConfirmation(isPresented: Binding<Bool>, rooms: GroupRooms, error failure: Binding<String?>) -> some View {
        let confirm = SetupConfirmation.turnOffIsolation
        return confirmationDialog(confirm.title, isPresented: isPresented, titleVisibility: .visible) {
            Button(confirm.action) {
                Task {
                    do {
                        try await rooms.turnOffTurnIsolation()
                    } catch {
                        failure.wrappedValue = error.localizedDescription
                    }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(confirm.message)
        }
    }
}
