import HermesKit
import SwiftUI

/// A helper's sub-thread (`helperDetail`, `docs/helpers.md` §4): its saved messages drawn with
/// the app's own chat parts, its own message box while it runs, and "Follow up in main chat"
/// once it has ended. On iPhone a page (or a sheet over a call); on iPad and Mac the Inspector.
struct HelperDetailView: View {
    @Environment(\.scenePhase) private var scenePhase
    enum Style { case page, inspector }

    let store: HelperStore
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let helperID: String
    let style: Style

    /// Where the top bar ends: the composer's menus stop there.
    @State private var ceiling: CGFloat?
    @State private var confirmingStop = false
    @Environment(\.inInspectorTab) private var inInspectorTab
    @Environment(\.inspectorPaneFill) private var paneFill
    @Environment(\.dismiss) private var dismiss

    /// The bubble colour: the surface, or the canvas where the Inspector's desk pane is the
    /// surface (`inspectorPaneFill`), so a user bubble and a note still stand out from the pane.
    private var bubbleFill: Color {
        paneFill == Theme.surface ? Theme.canvas : Theme.surface
    }
    @State private var position = ScrollPosition(edge: .bottom)
    /// Following the newest line, until the person scrolls up.
    @State private var follows = true
    @State private var isDragging = false
    @State private var savedMessages: [SessionMessage]?
    @State private var loadedHelperID: String?

    private var helper: Helper? { store.helper(helperID) }
    private var team: HelperTeam? { store.team(containing: helperID) }

    /// Which surface shows this thread, for what a waiting approval closes (`docs/helpers.md` §2).
    private var surface: HelperThreadSurface {
        switch style {
        case .page:
            return store.callHelper == helperID ? .callSheet : .pushedPage
        case .inspector:
            return conversation.inspectorIfLoaded?.showsAsPanel == true ? .sidePanel : .inspectorSheet
        }
    }

    private var title: String {
        guard let helper, let team else { return String(localized: "Helper") }
        return HelperFollowUp.name(of: helper, number: team.number(of: helper))
    }

    var body: some View {
        Group {
            if let helper, let team {
                content(helper, team)
            } else {
                StateMessage(symbol: "person.2", title: String(localized: "Helper not found"), message: nil)
            }
        }
        .background(style == .page ? Theme.canvas : Color.clear)
        // The thread's replies never touch the main chat's draft or its messages: no quoting,
        // no Inspector cards, no checkpoint undo, no Listen (`docs/helpers.md` §4).
        .environment(\.quoteActions, QuoteActions(isEnabled: false))
        .environment(\.chatInspector, nil)
        .environment(\.checkpoints, nil)
        .environment(\.listenContext, nil)
        .task(id: "\(helperID):\(helper?.childSessionID ?? ""):\(helper?.status.isLive == true):\(scenePhase == .background)") {
            if loadedHelperID != helperID {
                loadedHelperID = helperID
                savedMessages = nil
            }
            guard scenePhase != .background else {
                store.stopTail(helperID)
                return
            }
            await followThread()
        }
        .onAppear {
            if style == .page { store.pageAppeared() }
            takePageClose(store.pageClose)
        }
        .onDisappear {
            if style == .page { store.pageDisappeared() }
            store.stopTail(helperID)
        }
        // A pushed page the store asks to close closes itself by the Back button's route (SwiftUI
        // `dismiss`), so the navigation stack pops this one page rather than the whole detail.
        .onChange(of: store.pageClose) { _, request in
            takePageClose(request)
        }
        // An approval that waits is never hidden under the thread: the surfaces that would cover
        // it close, so the approval card shows (`docs/helpers.md` §2).
        .onChange(of: conversation.approvalQueue.isEmpty, initial: true) { _, isEmpty in
            guard HelperThreadVisibility(surface: surface, approvalWaits: !isEmpty).closes else { return }
            if store.pushedHelper == helperID { store.closePushedHelper() }
            if store.callHelper == helperID { store.callHelper = nil }
            if style == .inspector {
                if store.shownHelper == helperID { store.shownHelper = nil }
                conversation.inspectorIfLoaded?.isPresented = false
            }
        }
    }

    /// A close request for this pushed page: take it and close by the Back button's route. Only
    /// the pushed page it names takes it; the sheet over a call closes by `callHelper`.
    private func takePageClose(_ request: HelperStore.PageClose?) {
        guard style == .page, let request, request.helperID == helperID,
              store.pushedHelper == helperID, store.callHelper != helperID else { return }
        store.pageDidTakeClose(request)
        dismiss()
    }

    private func content(_ helper: Helper, _ team: HelperTeam) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if style == .inspector {
                    InspectorHeader(title: title, onBack: { store.shownHelper = nil },
                                    onClose: inInspectorTab ? nil : { store.shownTeam = nil; store.shownHelper = nil })
                }
                header(helper, team)
                thread(helper, team)
            }
            .padding(.horizontal, style == .page ? 16 : 12)
            .padding(.top, style == .page ? 4 : 0)
            .padding(.bottom, 20)
            .frame(maxWidth: style == .page ? 640 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition($position)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .onScrollPhaseChange { _, phase in isDragging = phase == .interacting || phase == .decelerating }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.containerSize.height >= geometry.contentSize.height - 40
        } action: { _, atEnd in
            if isDragging { follows = atEnd }
        }
        .onChange(of: savedMessages?.count) {
            guard follows else { return }
            withAnimation(.easeOut(duration: 0.24)) { position.scrollTo(edge: .bottom) }
        }
        .onChange(of: store.notes[helperID]?.count) {
            guard follows else { return }
            withAnimation(.easeOut(duration: 0.24)) { position.scrollTo(edge: .bottom) }
        }
        .overlay { CeilingMarker(ceiling: $ceiling) }
        .bottomBarClearOfFold(ceiling: ceiling) { bottomBar(helper, team) }
        .toolbar { toolbar(helper, team) }
        .modifier(HelperThreadTitle(title: title, isPage: style == .page))
        .confirmationDialog("Stop helper \(team.number(of: helper))?", isPresented: $confirmingStop, titleVisibility: .visible) {
            Button("Stop Helper", role: .destructive) { store.stop(helper) }
        } message: {
            Text("It has written files. What it wrote so far stays.")
        }
        .helperStopAlert(store)
    }

    // MARK: Header

    private func header(_ helper: Helper, _ team: HelperTeam) -> some View {
        let number = team.number(of: helper)
        return HStack(alignment: .center, spacing: 10) {
            BotFace(appearance: helperAppearance, size: 30, isWorking: false)
                .environment(\.pausesDecorativeMotion, true)
                .overlay(alignment: .bottomTrailing) {
                    if helper.status.isFailure {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.danger)
                    }
                }
                .accessibilityHidden(true)
            // The title above already names the helper: once there, status and time beside it.
            Text("Helper \(number) of \(helper.parentID.map { team.children(of: $0).count } ?? team.total)")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
            Spacer(minLength: 6)
            HelperStatusTag(helper: helper, team: team)
        }
        .padding(.top, style == .page ? 4 : 0)
        .accessibilityElement(children: .combine)
    }

    /// The same face as the helper's card and the bar: the chat's Bot, or the main profile.
    private var helperAppearance: BotAppearance {
        if let roster = workspace.roster {
            if let name = conversation.botName, let bot = roster.bot(named: name) {
                return roster.appearance(for: bot)
            }
            if let main = roster.visibleBots.first(where: \.isDefault) {
                return roster.appearance(for: main)
            }
        }
        return BotAppearance(profile: "hermes")
    }

    // MARK: Thread

    /// Notes still waiting to be read or read, in order.
    private var openNotes: [HelperStore.HelperNote] {
        (store.notes[helperID] ?? []).filter { $0.state == .waiting || $0.state == .read }
    }

    @ViewBuilder
    private func thread(_ helper: Helper, _ team: HelperTeam) -> some View {
        let number = team.number(of: helper)
        if let messages = savedMessages {
            // One build for the whole thread, notes as steer rows: a note never splits a turn.
            let items = HelperThreadOrder.items(messages, notes: openNotes.map { note in
                HelperThreadNote(id: note.id, text: note.text, state: note.state == .waiting ? .waiting : .read, sentAt: note.sentAt)
            })
            VStack(alignment: .leading, spacing: 18) {
                ForEach(items) { item in
                    itemView(item, number: number)
                }
                endLine(helper, messages: messages)
            }
        } else {
            fallback(helper)
            ForEach(openNotes) { note in
                noteBubble(note, number: number)
            }
        }
        notes(helper, team)
    }

    @ViewBuilder
    private func itemView(_ item: TranscriptItem, number: String) -> some View {
        switch item {
        case .user(let entry):
            if entry.isSteer {
                FollowUpBubble(text: entry.text, caption: .helperNote(number, waiting: entry.isWaiting), isPending: entry.isWaiting, fill: bubbleFill)
            } else {
                UserBubble(entry: entry, images: [], fill: bubbleFill)
            }
        case .assistant(let turn):
            AssistantTurnView(turn: turn, rowKey: turn.id, noteRecipient: number, noteFill: bubbleFill)
        case .notice(let notice):
            Text(notice.text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .command(let command):
            Text("/\(command.name) \(command.argument ?? "")")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
        }
    }

    @ViewBuilder
    private func noteBubble(_ note: HelperStore.HelperNote, number: String) -> some View {
        switch note.state {
        case .waiting:
            FollowUpBubble(text: note.text, caption: .helperNote(number, waiting: true), isPending: true, fill: bubbleFill)
        case .read:
            FollowUpBubble(text: note.text, caption: .helperNote(number, waiting: false), fill: bubbleFill)
        case .missed, .notSent:
            HelperMissedNoteCard(note: note, number: number, store: store, helperID: helperID)
        }
    }

    /// What it ended as, when the last thread read missed the end (Hermes lets the thread go).
    @ViewBuilder
    private func endLine(_ helper: Helper, messages: [SessionMessage]) -> some View {
        if helper.status.isFinished {
            let summary = helper.cleanSummary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let hasSummary = !summary.isEmpty && messages.contains { $0.content.text.trimmingCharacters(in: .whitespacesAndNewlines) == summary }
            if !summary.isEmpty, !hasSummary {
                AssistantTurnView(turn: AssistantTurn(id: "helper-end-\(helper.id)", answer: summary, state: .complete), rowKey: "helper-end-\(helper.id)")
            } else if helper.status.isFailure || helper.status == .interrupted {
                Text(HelperFormat.failureLine(helper))
                    .font(.subheadline)
                    .foregroundStyle(helper.status.isFailure ? Theme.danger : Theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// No live transcript (it hasn't started, or it finished and Hermes let it go): what the events said.
    @ViewBuilder
    private func fallback(_ helper: Helper) -> some View {
        let tools = helper.status.isFinished && !helper.outputTail.isEmpty ? helper.outputTail : helper.recentTools
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(tools.enumerated()), id: \.offset) { _, line in
                Text("\(Text("▸").foregroundStyle(Theme.tertiaryText)) \(Text(line.tool).foregroundStyle(line.isError ? Theme.danger : Theme.primaryText)) \(Text(line.preview).foregroundStyle(line.isError ? Theme.danger : Theme.secondaryText))")
                    .font(.footnote.monospaced())
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let summary = helper.cleanSummary {
                AssistantTurnView(turn: AssistantTurn(id: "helper-fallback-\(helper.id)", answer: summary, state: .complete), rowKey: "helper-fallback-\(helper.id)")
            } else if helper.status.isFailure {
                Text(HelperFormat.failureLine(helper))
                    .font(.subheadline)
                    .foregroundStyle(Theme.danger)
            } else if helper.status == .running, tools.isEmpty {
                ShimmerText(text: String(localized: "Thinking…"), font: .footnote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Notes the helper never read or that never reached it: offered below the thread.
    @ViewBuilder
    private func notes(_ helper: Helper, _ team: HelperTeam) -> some View {
        let number = team.number(of: helper)
        ForEach((store.notes[helperID] ?? []).filter(\.isSettled)) { note in
            HelperMissedNoteCard(note: note, number: number, store: store, helperID: helperID)
        }
    }

    private func followThread() async {
        guard let current = helper else { return }
        guard let child = current.childSessionID, !child.isEmpty else {
            if current.status.isLive, !current.isSynthetic { store.startTail(helperID) }
            // No saved thread to load: the page's own details are on screen.
            store.pageOpened(current, load: .noSession)
            return
        }
        guard let roster = conversation.gatewayRosterForHelpers else {
            // No connection: the page has not loaded, so the mark stays.
            if current.status.isLive, !current.isSynthetic { store.startTail(helperID) }
            return
        }
        while !Task.isCancelled {
            store.stopTail(helperID)
            var retry = false
            do {
                let page = try await roster.transcript(storedSessionID: child, profile: conversation.helperProfile,
                                                       limit: 100, toolPreviewChars: 500)
                guard !Task.isCancelled else { return }
                if savedMessages != page.messages { savedMessages = page.messages }
                if let helper = helper { store.pageOpened(helper, load: .loaded) }
            } catch {
                guard !Task.isCancelled else { return }
                let load = HelperPageLoad(error)
                let live = helper?.status.isLive == true
                if live, helper?.isSynthetic == false { store.startTail(helperID) }
                if let helper = helper { store.pageOpened(helper, load: load) }
                // A live helper always keeps reading; an ended one retries a failed read,
                // unless the session is gone: reading again cannot bring it back.
                guard live || load != .notFound else { return }
                retry = true
            }
            guard helper?.status.isLive == true || retry else { return }
            try? await Task.sleep(for: .seconds(PowerState.shared.isLowPower ? 15 : 3))
        }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private func bottomBar(_ helper: Helper, _ team: HelperTeam) -> some View {
        switch HelperThreadBox(helper: helper) {
        case .compose:
            HelperThreadComposer(helper: helper, team: team, store: store) {
                if helper.hasWritten { confirmingStop = true } else { store.stop(helper) }
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
            .transition(ComposerView.rowAppears)
        case .waitingForSlot, .notTakingNotes:
            if let note = HelperThreadBox(helper: helper).note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: 520)
            }
        case .ended:
            VStack(spacing: 8) {
                if helper.status.isFailure, helper.parentID == nil {
                    Button {
                        store.askToRetry(helper, in: team)
                    } label: {
                        Label("Ask Hermes to Retry", systemImage: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .buttonStyle(.glass)
                }
                Button {
                    store.followUpInMainChat(helper)
                } label: {
                    Label("Follow up in main chat", systemImage: "arrow.turn.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.inkForeground)
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.ink)
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder
    private func toolbar(_ helper: Helper, _ team: HelperTeam) -> some ToolbarContent {
        if style == .page {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let text = transcriptCopy, !text.isEmpty {
                        Button("Copy Transcript", systemImage: "doc.on.doc") { Pasteboard.copy(text) }
                    }
                    Button("Copy Goal", systemImage: "text.quote") { Pasteboard.copy(helper.goal) }
                    if store.shownTeam != team.id {
                        Button("Open Team", systemImage: "person.2") { store.closePushedHelper(); store.shownTeam = team.id }
                    }
                    if helper.status.isLive {
                        Divider()
                        Button(helper.status == .queued ? "Cancel Helper" : "Stop Helper", systemImage: "stop", role: .destructive) {
                            if helper.hasWritten { confirmingStop = true } else { store.stop(helper) }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More")
            }
        }
    }

    private var transcriptCopy: String? {
        if let savedMessages {
            let text = savedMessages.compactMap { message -> String? in
                let words = message.content.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return words.isEmpty ? nil : words
            }.joined(separator: "\n\n")
            return text.isEmpty ? nil : text
        }
        return store.tails[helperID]?.text
    }
}

/// The page's title only on a pushed page; in the Inspector the header names the helper.
private struct HelperThreadTitle: ViewModifier {
    let title: String
    let isPage: Bool

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .modifier(PageTitleIf(title: title, isPage: isPage))
        #else
        content
        #endif
    }
}

#if os(iOS)
private struct PageTitleIf: ViewModifier {
    let title: String
    let isPage: Bool

    func body(content: Content) -> some View {
        if isPage {
            content.navigationTitle(title).toolbarTitleDisplayMode(.inline)
        } else {
            content
        }
    }
}
#endif

/// The thread's own message box, text only, with Stop inside it (`docs/helpers.md` §4). It
/// writes to the thread's own draft, never the main chat's.
private struct HelperThreadComposer: View {
    let helper: Helper
    let team: HelperTeam
    let store: HelperStore
    let onStop: () -> Void

    @FocusState private var focused: Bool

    private var number: String { team.number(of: helper) }

    private var text: Binding<String> {
        Binding(get: { store.threadDraft(for: helper.id) }, set: { store.setThreadDraft($0, for: helper.id) })
    }

    private var trimmed: String {
        store.threadDraft(for: helper.id).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSend: Bool { !trimmed.isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField(String(localized: "Message helper \(number)"), text: text, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .font(Theme.Typography.message)
                .foregroundStyle(Theme.primaryText)
                .focused($focused)
                .padding(.leading, 14)
                .padding(.vertical, 11)
                .frame(minHeight: 44)
                .accessibilityLabel(String(localized: "Message helper \(number)"))
            Button {
                if canSend {
                    store.steer(helper, text: trimmed)
                    store.setThreadDraft("", for: helper.id)
                    focused = true
                } else {
                    onStop()
                }
            } label: {
                Image(systemName: canSend ? "arrow.up" : "stop.fill")
                    .font(.system(size: canSend ? 14 : 12, weight: .bold))
                    .foregroundStyle(Theme.inkForeground)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(Theme.ink))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(canSend ? String(localized: "Send to helper \(number)") : String(localized: "Stop helper \(number)"))
        }
        .padding(.trailing, 4)
        .glassEffect(.regular, in: .rect(cornerRadius: 24))
    }
}
