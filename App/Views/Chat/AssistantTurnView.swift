import HermesKit
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Hermes' reply, top to bottom (`docs/chat.md` §1): the turn header, the plan, the steps
/// with their attachments, the answer, its sources, the actions, then quiet notes.
struct AssistantTurnView: View, Equatable {
    let turn: AssistantTurn
    /// Steers sent into this turn that Hermes hasn't read yet (dashed until it does).
    var pendingSteers: [FollowUpRecord] = []
    var status: String?
    /// `status` says the message waits for the gateway ("Waiting for MacBook Pro…"): a wait, so
    /// its words hold still.
    var statusWaits = false
    /// Hermes waits on a question or other request on its card (`docs/chat.md` §4a): the header
    /// says so, still and orange, rather than shimmering the tool asking it.
    var waitsForAnswer = false
    var isStopping = false
    var onBranch: BranchAction?
    /// Helper teams no call in the transcript claims: the latest reply shows them.
    var extraTeamIDs: [String] = []
    /// The chat the turn's notes act on: whose memory they open, which board Open Board shows.
    var memoryContext: MemoryNoteContext?
    /// The row's identity in the transcript, what a turn without calls keeps its fold by.
    var rowKey: String?
    /// In a helper's thread: the helper's number for the caption of a note still waiting to be read.
    var noteRecipient: String?
    /// The note bubbles' colour: the surface, or the canvas in a helper's thread on the Inspector's
    /// surface pane (`inspectorPaneFill`), so a note still stands out from the pane.
    var noteFill = Theme.surface
    /// It answers a voice message: it opens with the Bot's voice (`docs/voice.md` §2). The
    /// latest such reply may play by itself.
    var answersVoice: SpokenReply = .none
    /// Who asks its questions: "Hermes", or the Bot (`SettledQuestionView`).
    var asker = "Hermes"
    /// The chat's failure row sits under this reply and says why once (`run.failed`,
    /// `docs/chat.md` §2): the reply draws no failure line of its own.
    var failureBelow = false

    enum SpokenReply: Equatable {
        case none, earlier, latest
    }

    /// A reply compares by what it's drawn from, so one that's done is skipped while another
    /// streams in (`.equatable()` in the transcript). SwiftUI's own comparison of these fields
    /// never held: every reply in the chat redrew, actions and menus included, for each word.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn && lhs.status == rhs.status && lhs.statusWaits == rhs.statusWaits && lhs.isStopping == rhs.isStopping
            && lhs.waitsForAnswer == rhs.waitsForAnswer
            && lhs.rowKey == rhs.rowKey && lhs.noteRecipient == rhs.noteRecipient && lhs.noteFill == rhs.noteFill
            && lhs.pendingSteers == rhs.pendingSteers
            && lhs.extraTeamIDs == rhs.extraTeamIDs && lhs.onBranch == rhs.onBranch
            && lhs.memoryContext == rhs.memoryContext && lhs.answersVoice == rhs.answersVoice
            && lhs.asker == rhs.asker && lhs.failureBelow == rhs.failureBelow
    }

    @Environment(\.helperStore) private var helperStore
    @Environment(\.botHelperStore) private var botHelperStore
    @Environment(\.quoteActions) private var quoteActions
    #if os(macOS)
    @Environment(\.selectedReplyWords) private var selectedReplyWords
    #endif
    @Environment(\.checkpoints) private var checkpoints
    /// Artifacts and pages open in the chat's Inspector (`docs/inspector.md`).
    @Environment(\.chatInspector) private var inspector
    @AppStorage(PreferenceKey.showUsage) private var alwaysShowsUsage = false
    @AppStorage(PreferenceKey.expandAgentActivity) private var expandWhileWorking = false
    @State private var showsUsage = false
    /// Outside a chat (no `disclosures`): the person opened or closed the steps here.
    @State private var localExpanded: Bool? = Disclosure.debugOpens("turns") ? true : nil
    @Environment(\.disclosures) private var disclosures
    /// Who reads this chat's replies aloud, and in which voice (`docs/voice.md` §3).
    @Environment(\.listenContext) private var listenContext
    @Environment(\.widgetHost) private var widgetHost
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var steerSpace

    /// What the turn's fold is remembered by: its first call's id (`AssistantTurn.foldKey`), else
    /// the row's identity in the transcript.
    private var foldKey: String { turn.foldKey ?? rowKey ?? turn.id }

    /// The person opened or closed the steps; `nil` follows the preference.
    private var userExpanded: Bool? {
        disclosures?.turn(foldKey) ?? localExpanded
    }

    private var isExpanded: Bool {
        userExpanded ?? (turn.isWorking && expandWhileWorking)
    }

    private func setExpanded(_ isOpen: Bool) {
        if let disclosures {
            disclosures.setTurn(foldKey, open: isOpen)
        } else {
            localExpanded = isOpen
        }
    }

    /// What the reply reads as right now (`AssistantTurn.reading`): what Hermes said between steps
    /// stays in this place, muted, while it works with the steps folded; the reply once it's there.
    private var shownText: (text: String, isInterim: Bool)? {
        turn.reading(stepsOpen: isExpanded)
    }

    private var showsWork: Bool { turn.showsWork }

    /// Where VoiceOver lands reading back onto this reply (`AssistantTurn.landing`, `docs/chat.md`
    /// §1), with what only the view knows.
    private var landingEnd: ReplyLanding? {
        turn.landing(stepsOpen: isExpanded, showsUsage: alwaysShowsUsage || showsUsage,
                     showsCards: memoryContext != nil, isLatestOnBranch: onBranch?.isLatest == true,
                     failureBelow: failureBelow)
    }

    /// What the memory tool did during the turn (`memoryNote`).
    private var memoryChanges: [MemoryChange] { turn.memoryChanges }

    /// Pages the turn found, cited under the reply.
    private var sources: [SearchResult] {
        turn.steps.flatMap { step -> [SearchResult] in
            if case .tool(let tool) = step { return tool.searchResults }
            return []
        }
    }

    /// The turn handed work to helpers (`delegate_task`), or shows a team nothing else claims.
    /// Only then does it read the helpers, so a busy team redraws just its own turn.
    private var delegates: Bool {
        !extraTeamIDs.isEmpty || turn.steps.contains { step in
            if case .tool(let tool) = step { return tool.name == "delegate_task" }
            return false
        }
    }

    /// Deterministic list of helpers from `teams`, plus a map from helper id to its team id.
    private static func helperDetails(from slots: [TurnTeams.Slot]) -> (helpers: [Helper], teamIDs: [String: String], primaryTeamID: String?) {
        var helpers: [Helper] = []
        var seen: Set<String> = []
        var teamIDs: [String: String] = [:]
        var primaryTeamID: String?
        for slot in slots {
            guard case .team(let team) = slot else { continue }
            if primaryTeamID == nil { primaryTeamID = team.id }
            let ordered = team.topLevel + team.order.compactMap { team.helpers[$0] }
            for helper in ordered where seen.insert(helper.id).inserted {
                helpers.append(helper)
                teamIDs[helper.id] = team.id
            }
        }
        return (helpers, teamIDs, primaryTeamID)
    }

    /// Operational warning paragraphs excluding policy refusals already rendered neutrally by
    /// `OutcomeFirstCollapsedBlock` (`neutralRefusalBlock`, never red or amber warning). Uses
    /// `OutcomeWorkSummary.resolve` on a zero-step warning turn so non-zero exit-code lines are
    /// never dropped while genuine refusals are not duplicated.
    private func operationalWarning(finishedOutcome: OutcomeWorkSummary?) -> String? {
        guard let warning = turn.warning, !warning.isEmpty else { return nil }
        guard !isExpanded else { return warning }
        if let finishedOutcome, finishedOutcome.refusals.isEmpty { return warning }
        let kept = warning
            .components(separatedBy: "\n\n")
            .filter { paragraph in
                let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return false }
                var warningTurn = AssistantTurn(id: turn.id)
                warningTurn.warning = trimmed
                let resolved = OutcomeWorkSummary.resolve(turn: warningTurn)
                return resolved.refusals.isEmpty
            }
        return kept.isEmpty ? nil : kept.joined(separator: "\n\n")
    }

    var body: some View {
        let teams = delegates ? helperStore.map { TurnTeams.slots(for: turn, extra: extraTeamIDs, store: $0) } ?? [] : []
        let helperInfo = Self.helperDetails(from: teams)
        // Single helper cards already show every helper and its failure; the outcome block does
        // not repeat them.
        let showsHelperCards = teams.contains { slot in
            guard case .team(let team) = slot else { return false }
            return !team.isFinished || HelperCards.canShow(team)
        }
        // Resolve collapsed outcome summary once here ONLY for finished, collapsed turns so
        // streaming answer tokens never re-parse tool payloads or TurnChanges.of(turn) per token,
        // and pass it into WorkSummaryView to avoid resolving twice.
        let finishedOutcome: OutcomeWorkSummary? = (!turn.isWorking && !isExpanded)
            ? OutcomeWorkSummary.resolve(turn: turn, helpers: showsHelperCards ? [] : helperInfo.helpers)
            : nil
        let visibleFailures = finishedOutcome?.failures.filter { failure in
            if failureBelow, case .turn = failure.source { return false }
            return true
        } ?? []
        let hasFinishedCollapsedOutcome = finishedOutcome.map { summary in
            !visibleFailures.isEmpty || !summary.refusals.isEmpty || summary.fileChanges != nil
        } ?? false
        let allTeamsFinished = !teams.isEmpty && teams.allSatisfy { slot in
            if case .team(let team) = slot { return team.isFinished }
            return false
        }
        let suppressesCollapsedTeamSummary = !turn.isWorking && hasFinishedCollapsedOutcome && allTeamsFinished
        // Suppress the footer failure only when OutcomeFirstCollapsedBlock renders the turn-level
        // failure or turn-level refusal itself (not merely an earlier tool/helper failure).
        let suppressesFooterFailure = !isExpanded && (
            visibleFailures.contains { if case .turn = $0.source { return true }; return false }
            || (finishedOutcome?.refusals.contains { $0.id == "turn:\(turn.id)" } ?? false)
        )

        VStack(alignment: .leading, spacing: 12) {
            // Operational warnings Hermes raised (model fallback, compression): refusals render
            // neutrally inside the outcome-first work block (`neutralRefusalBlock`).
            if let warning = operationalWarning(finishedOutcome: finishedOutcome) {
                TurnWarnings(text: warning)
                    // Its own animation: one on the whole turn animated whatever else changed with it.
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -6)).animation(Theme.gentle))
            }
            if showsWork || hasFinishedCollapsedOutcome {
                WorkSummaryView(
                    turn: turn,
                    status: status,
                    statusWaits: statusWaits,
                    waitsForAnswer: waitsForAnswer,
                    isStopping: isStopping,
                    helpers: HelperHeadline(teams),
                    turnHelpers: helperInfo.helpers,
                    hidesHelperOutcome: showsHelperCards,
                    preResolvedOutcome: finishedOutcome,
                    failureBelow: failureBelow,
                    teamIDForHelper: helperInfo.teamIDs,
                    primaryTeamID: helperInfo.primaryTeamID,
                    isExpanded: isExpanded
                ) {
                    setExpanded(!isExpanded)
                    if turn.usage != nil { withAnimation(Theme.Motion.release(reduceMotion: reduceMotion)) { showsUsage.toggle() } }
                }
                .equatable()
                .environment(\.voiceOverLandingEnds, landingEnd == .header)
            }
            if let models = turn.models {
                ModelsCard(progress: models, isWorking: turn.isWorking)
            }
            // Helper cards (`HelperCardList`) stay in place while each helper runs and once it
            // ends; a run with incomplete details keeps its summary row.
            if let helperStore, !teams.isEmpty {
                TurnTeams(slots: teams, turnIsWorking: turn.isWorking, store: helperStore,
                          suppressSummary: suppressesCollapsedTeamSummary)
            }
            // A Bot chat gets its helper cards here, and nothing else from the helpers' store.
            if helperStore == nil, let botHelperStore, delegates {
                BotHelperCards(turn: turn, extraTeamIDs: extraTeamIDs, store: botHelperStore)
            }
            // Steers Hermes read come before what it went on to say. With the steps folded, the
            // risk notes from after each steer show after it, where the page was read.
            let afterSteers = showsWork && !isExpanded && !turn.isWorking ? Array(turn.foldedAttachmentGroups.dropFirst()) : []
            ForEach(Array(steerBubbles.filter { !$0.isPending }.enumerated()), id: \.element.id) { index, bubble in
                steerBubble(bubble)
                if afterSteers.indices.contains(index) {
                    ForEach(afterSteers[index]) { tool in
                        ToolAttachments(tool: tool)
                    }
                }
            }
            // Questions Hermes asked on the way, each with the person's answer beside it
            // (`docs/quick-actions.md` §1), before what it went on to say.
            ForEach(turn.questions) { question in
                SettledQuestionView(question: question, asker: asker)
            }
            // Audio the Bot sent plays before its words (`listenStrip`, `docs/voice.md` §2).
            ForEach(turn.audio) { audio in
                ListenStrip(audio: audio)
            }
            // A reply to a voice message opens with the Bot's voice reading it (replies in kind).
            if answersVoice != .none, !turn.isWorking, !turn.answer.isEmpty, let reading = listenReading {
                ReplyListenStrip(reading: reading, isLatest: answersVoice == .latest,
                                 isFresh: turn.finishedAt.map { Date.now.timeIntervalSince($0) < 60 } ?? false)
            }
            if let shown = shownText {
                // Widgets draw where their directives are (`docs/widgets.md` §2); the sentence Listen
                // is reading is lit up (`docs/voice.md` §3).
                ListenLitReply(turnID: turn.id, text: turn.isWorking ? StreamingMarkdown.displayed(shown.text) : replyText(shown.text),
                               streaming: turn.isWorking)
                    // Only the tone eases; the words switch at once, never drawn over each other.
                    .animation(Theme.Motion.replace(reduceMotion: reduceMotion)) { $0.opacity(shown.isInterim ? 0.55 : 1) }
                    .contextMenu { replyMenu }
                    // Its last paragraph, heading or list item is where VoiceOver lands only when
                    // nothing is drawn below the text (`docs/chat.md` §1).
                    .environment(\.voiceOverLandingEnds, landingEnd == .reply)
                    #if os(macOS)
                    .environment(\.selectionReply, selectionReply)
                    #else
                    .environment(\.replyQuote, replyQuote)
                    #endif
                    // Code and tables scroll sideways themselves: those replies take Reply from the menu.
                    .modifier(SwipeToReply(rowID: turn.id, isEnabled: canQuote && !Self.scrollsSideways(turn.answer)) {
                        quoteActions.reply(.assistant(turn), quoteActions.assistantName, turn.copyableText)
                    })
                    // A reply that arrives whole (Bots answer that way) fades in under the
                    // message instead of appearing in a frame. Only within a turn already shown:
                    // rows that come in carry their own transition.
                    .transition(reduceMotion ? .identity : .opacity.animation(Theme.gentle))
            }
            // One still waiting sits at the end, where it was sent; read, it glides into place.
            ForEach(steerBubbles.filter(\.isPending)) { bubble in
                steerBubble(bubble)
            }
            // What the reply made or opened, as cards that open in the Inspector (`artifactCard`).
            if let inspector, !turn.isWorking {
                TurnInspectorCards(turn: turn, inspector: inspector)
            }
            if !turn.isWorking, !turn.answer.isEmpty, !sources.isEmpty {
                SourcesRow(results: sources)
            }
            footer(suppressesFailure: suppressesFooterFailure)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .motionContract(.release, value: steerBubbles)
        // A finished team known only from the snapshot, or a past run, fills in from its saved
        // tree, as in regular chats, so the cards come back after a restart.
        .task(id: botTreeTaskID) {
            guard helperStore == nil, delegates, let store = botHelperStore else { return }
            let ids = botTreeIDs(store)
            guard !ids.isEmpty else { return }
            await store.listSavedTrees()
            for id in ids { await store.loadTree(delegationID: id) }
        }
    }

    private func botTreeIDs(_ store: HelperStore) -> [String] {
        TurnTeams.slots(for: turn, extra: extraTeamIDs, store: store).compactMap { slot in
            switch slot {
            case .stored(let stored): stored.delegationID
            case .team(let team): team.isPartial ? team.id : nil
            }
        }.sorted()
    }

    private var botTreeTaskID: String {
        guard helperStore == nil, delegates, let store = botHelperStore else { return "" }
        return "\(store.isConnected)-\(botTreeIDs(store).joined(separator: ","))"
    }

    private func steerBubble(_ bubble: SteerBubbleItem) -> some View {
        FollowUpBubble(
            text: bubble.text,
            caption: bubble.caption,
            isPending: bubble.isPending,
            indicator: SteerIndicatorState(phase: bubble.isPending ? .unreadWaiting : .read),
            fill: noteFill
        )
            .matchedGeometryEffect(id: bubble.id, in: steerSpace)
            // One leaves only to show after the transcript (carried over, missed): no fade over the reply.
            .transition(reduceMotion ? .identity : .asymmetric(insertion: .offset(y: 14).combined(with: .opacity), removal: .identity))
    }

    struct SteerBubbleItem: Identifiable, Equatable {
        let id: String
        let text: String
        let caption: FollowUpBubbleCaption
        let isPending: Bool
    }

    /// Steers Hermes read (with the step they came after), then those still waiting.
    private var steerBubbles: [SteerBubbleItem] {
        let read = turn.steers.filter { !$0.isWaiting }.enumerated().map { index, note in
            SteerBubbleItem(id: "steer-\(index)", text: note.text, caption: .steerRead(after: turn.stepTitle(before: note.afterStep)), isPending: false)
        }
        let unread = turn.steers.filter(\.isWaiting).enumerated().map { index, note in
            let caption: FollowUpBubbleCaption = noteRecipient.map { .helperNote($0, waiting: true) }
                ?? FollowUpBubbleCaption(symbol: FollowUpMode.steer.symbol, text: String(localized: "Steer · waiting to be read"))
            return SteerBubbleItem(id: "unread-\(index)", text: note.text, caption: caption, isPending: true)
        }
        let waiting = pendingSteers.enumerated().compactMap { index, record in
            record.caption.map { SteerBubbleItem(id: "steer-\(read.count + index)", text: record.text, caption: $0, isPending: true) }
        }
        return read + unread + waiting
    }

    /// A finished reply without its artifacts' code: each shows as a card instead.
    /// This reply, to read aloud (Listen): the text the chat draws, so the sentence being read
    /// lights up in it, and each widget as its words (a scheduled report as a brief, `docs/voice.md` §3).
    /// None while the reply streams: its menu is built on every redraw, and reading the words
    /// for each was a third of the row's time.
    private var listenReading: ListenPlayer.Reading? {
        guard !turn.isWorking, let listenContext, !turn.answer.isEmpty else { return nil }
        let store = widgetHost?.store
        let words = SpokenWidgets.words(of: replyText(turn.answer), inlineWidgets: WidgetSettings.rendersInlineBlocks) { store?.payload($0) }
        return words.text.isEmpty ? nil : ListenPlayer.Reading(id: turn.id, text: words.text, context: listenContext, isPrivate: words.isPrivate)
    }

    private func replyText(_ text: String) -> String {
        guard inspector != nil else { return text }
        return ArtifactDetector.liftingArtifacts(from: text).text
    }

    /// Whether this reply's tools wrote files: their paths only, as counting each edit's lines
    /// on every redraw of a streaming reply was most of its time.
    private var editedFiles: Bool {
        !TurnFileEdits.paths(in: turn).isEmpty
    }

    /// A finished reply can be quoted (`docs/inbox.md` §4).
    private var canQuote: Bool {
        quoteActions.isEnabled && !turn.isWorking && !turn.copyableText.isEmpty
    }

    #if os(macOS)
    /// Words selected in a finished reply quote into the composer from Reply beside them
    /// (`docs/inbox.md` §4).
    private var selectionReply: SelectionReply? {
        guard canQuote, let words = selectedReplyWords else { return nil }
        let quoteActions = quoteActions, turn = turn
        return SelectionReply(words: words, rowID: turn.id, author: quoteActions.assistantName) { passage in
            quoteActions.reply(.assistant(turn), quoteActions.assistantName, passage)
        }
    }
    #else
    /// Words selected in a finished reply quote into the composer from Reply, first in the edit
    /// menu (`docs/inbox.md` §4).
    private var replyQuote: ReplyQuote? {
        guard canQuote else { return nil }
        let quoteActions = quoteActions, turn = turn
        return ReplyQuote(rowID: turn.id, author: quoteActions.assistantName) { passage in
            quoteActions.reply(.assistant(turn), quoteActions.assistantName, passage)
        }
    }
    #endif

    /// Code blocks and tables scroll sideways: a swipe there is theirs.
    static func scrollsSideways(_ text: String) -> Bool {
        text.containsBytes("```") || text.containsBytes("\n|")
    }

    /// `Overlays.replyMenu`.
    @ViewBuilder
    private var replyMenu: some View {
        if canQuote {
            Button("Reply", systemImage: "arrowshape.turn.up.left") {
                quoteActions.reply(.assistant(turn), quoteActions.assistantName, turn.copyableText)
            }
            Button("Reply to Words…", systemImage: "text.quote") {
                quoteActions.choose(.assistant(turn), quoteActions.assistantName, turn.copyableText)
            }
            Divider()
        }
        Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(turn.copyableText) }
        #if os(iOS)
        if quoteActions.isEnabled, !turn.isWorking, !turn.copyableText.isEmpty {
            Button("Select Text", systemImage: "selection.pin.in.out") {
                quoteActions.select(quoteActions.assistantName, turn.copyableText)
            }
        }
        #endif
        if let reading = listenReading {
            ListenMenuItem(reading: reading)
        }
        ShareLink(item: turn.copyableText) { Label("Share…", systemImage: "square.and.arrow.up") }
        if let onBranch, onBranch.isLatest, !turn.isWorking {
            Divider()
            Button("Try Again", systemImage: "arrow.clockwise") { onBranch.tryAgain() }
            let models = onBranch.models
            if !models.isEmpty {
                Menu("Try Again with…", systemImage: "cpu") {
                    ForEach(models, id: \.0) { model, title in
                        Button(title) { onBranch.tryAgain(with: model) }
                    }
                }
            }
        }
        if let onBranch {
            Divider()
            Button("Branch from Here", systemImage: "arrow.triangle.branch") { onBranch() }
        }
        if let checkpoints, editedFiles {
            Divider()
            // Off: the off sheet, which offers Turn On.
            Button("Undo File Changes…", systemImage: "arrow.uturn.backward") { checkpoints.undo(turnID: turn.id) }
        }
        if turn.usage != nil {
            Button(showsUsage ? "Hide Usage" : "Show Usage", systemImage: "chart.bar") {
                withAnimation(Theme.spring) { showsUsage.toggle() }
            }
        }
    }

    @ViewBuilder
    private func footer(suppressesFailure: Bool) -> some View {
        switch turn.state {
        case .stopped:
            Text("Stopped")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Theme.surface, in: Capsule())
            if !turn.copyableText.isEmpty {
                MessageActions(text: turn.copyableText, listen: listenReading, onBranch: onBranch) { replyMenu }
                    .environment(\.voiceOverLandingEnds, landingEnd == .actions)
            }
        case .failed where turn.lostTrack || failureBelow || suppressesFailure:
            // Its header (`turnHeaderLost`), the outcome-first block, or the failure row under it says so once.
            EmptyView()
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(Theme.Typography.caption.weight(.medium))
                .foregroundStyle(Theme.warning)
                .modifier(VoiceOverLandingTarget())
                .environment(\.voiceOverLandingEnds, landingEnd == .failure)
        case .complete:
            if !turn.copyableText.isEmpty {
                MessageActions(text: turn.copyableText, listen: listenReading, onBranch: onBranch) { replyMenu }
                    .environment(\.voiceOverLandingEnds, landingEnd == .actions)
            }
            if let usage = turn.usage, alwaysShowsUsage || showsUsage {
                UsageFooter(usage: usage)
                    .modifier(VoiceOverLandingTarget())
                    .environment(\.voiceOverLandingEnds, landingEnd == .usage)
                    .transition(.opacity)
            }
        case .streaming, .waitingForApproval:
            EmptyView()
        }
        // Skills Hermes wrote in this turn (`docs/learned.md` §6), before what it remembered.
        if !turn.isWorking, case let learned = turn.createdSkills, !learned.isEmpty {
            LearnedSkillNotes(names: learned, context: memoryContext)
                .environment(\.voiceOverLandingEnds, landingEnd == .learned)
        }
        if !turn.isWorking, !memoryChanges.isEmpty {
            MemoryNotes(changes: memoryChanges, context: memoryContext)
                .environment(\.voiceOverLandingEnds, landingEnd == .memory)
        }
        // What Hermes's background self-review of this reply did (`review.summary`, `reviewNote`):
        // quietly here, never a row of its own between the turn and the next (`docs/chat.md` §1, 13).
        if !turn.isWorking, let review = turn.review {
            TurnNote(symbol: "checkmark.seal", text: String(localized: "Reviewed this reply · \(review)"))
                .modifier(VoiceOverLandingTarget())
                .environment(\.voiceOverLandingEnds, landingEnd == .review)
        }
        // Cards Hermes put on a board (`kanban_create`, `docs/board.md` §4).
        if !turn.isWorking, let memoryContext, case let cards = turn.addedCards, !cards.isEmpty {
            CardsAddedNote(cards: cards, context: memoryContext)
                .environment(\.voiceOverLandingEnds, landingEnd == .cards)
        }
        if let onBranch, onBranch.isLatest, !turn.isWorking, let percent = turn.usage?.contextPercent, percent >= 80 {
            ContextNotice(percent: percent) { onBranch.conversation.runCommand("compress", argument: nil) }
                .environment(\.voiceOverLandingEnds, landingEnd == .context)
        }
    }
}

/// The reply's words, the sentence Listen is reading lit up (`docs/voice.md` §3). Only this
/// reads the player, so a new sentence redraws this text rather than every turn in the chat.
private struct ListenLitReply: View {
    let turnID: String
    let text: String
    let streaming: Bool

    var body: some View {
        ReplyBody(text: text, streaming: streaming, caches: !streaming,
                  highlight: streaming ? nil : ListenPlayer.shared.highlight(for: turnID))
            .equatable()
    }
}

/// Listen or Stop Listening in a reply's menu, reading the player itself for the same reason.
private struct ListenMenuItem: View {
    let reading: ListenPlayer.Reading

    var body: some View {
        if ListenPlayer.shared.isReading(reading.id) {
            Button("Stop Listening", systemImage: "stop.circle") { ListenPlayer.shared.stop() }
        } else {
            Button("Listen", systemImage: "speaker.wave.2") { ListenPlayer.shared.play(reading) }
        }
    }
}

// MARK: - Actions

private struct MessageActions<More: View>: View {
    let text: String
    /// The reply to read aloud; `nil` while it's written or has no words.
    var listen: ListenPlayer.Reading?
    var onBranch: BranchAction?
    /// The rest of the reply menu (Try Again, Branch from Here, Show Usage…).
    @ViewBuilder var more: () -> More

    @State private var copied = false
    @State private var copyResetTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // The glyphs grow with the text, but stop where five of them still fit on the narrowest
    // iPhone at the largest size (`docs/chat.md` §5).
    @ScaledMetric(relativeTo: .body) private var scaledGlyph: CGFloat = 15
    @ScaledMetric(relativeTo: .body) private var scaledMoreGlyph: CGFloat = 13
    @ScaledMetric(relativeTo: .body) private var scaledSide: CGFloat = 32
    private var glyph: CGFloat { min(scaledGlyph, 24) }
    private var side: CGFloat { min(scaledSide, 44) }

    var body: some View {
        HStack(spacing: 2) {
            Button {
                Pasteboard.copy(text)
                copyResetTask?.cancel()
                if reduceMotion {
                    copied = true
                } else {
                    withAnimation(Theme.gentle) { copied = true }
                }
                AccessibilityNotification.Announcement(String(localized: "Copied")).post()
                copyResetTask = Task {
                    try? await Task.sleep(for: .seconds(BlockCopyCoordinator.receiptHoldDuration))
                    guard !Task.isCancelled else { return }
                    if reduceMotion {
                        copied = false
                    } else {
                        withAnimation(Theme.gentle) { copied = false }
                    }
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square")
                    .font(.system(size: glyph, weight: .semibold))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            }
            .help("Copy")
            .accessibilityLabel(copied ? "Copied" : "Copy")
            .onDisappear { copyResetTask?.cancel() }

            ShareLink(item: text) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: glyph, weight: .semibold))
            }
            .help("Share")
            .accessibilityLabel("Share")

            if let listen {
                // Listen (`docs/voice.md` §3): the reply in the Bot's own voice.
                let isListening = ListenPlayer.shared.isReading(listen.id)
                Button {
                    ListenPlayer.shared.toggle(listen)
                } label: {
                    Image(systemName: isListening ? "stop.circle" : "speaker.wave.2")
                        .font(.system(size: glyph, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                .help(isListening ? "Stop listening" : "Listen")
                .accessibilityLabel(isListening ? "Stop listening" : "Listen")
            }

            if let onBranch {
                Button { onBranch() } label: {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: glyph, weight: .semibold))
                }
                .help("Branch from here")
                .accessibilityLabel("Branch from here")
            }

            Menu(content: more) {
                Image(systemName: "ellipsis")
                    .font(.system(size: min(scaledMoreGlyph, 21), weight: .medium))
                    .frame(width: side, height: side)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            .accessibilityLabel("More")
            // The reply's last control: where VoiceOver lands reading back (`docs/chat.md` §1).
            .modifier(VoiceOverLandingTarget())
        }
        .buttonStyle(IconButtonStyle(size: side))
        .foregroundStyle(Theme.tertiaryText)
        .padding(.leading, -8)
        .sensoryFeedback(.success, trigger: copied) { _, new in new }
    }
}

// MARK: - Work summary

/// The turn header and, unfolded, the plan and the steps. Folded, outcome-first collapsed work
/// (`outcomeFirstCollapsed`, `OutcomeWorkSummary`) surfaces failures and neutral refusals,
/// verified file changes (`N files changed · Review`), and a compact count for finished helpers and
/// routine work one tap away; active pending decisions are owned by `ChatScreen`'s request dock
/// (`ApprovalCard` / `NeedsYouDock`) above the composer so Allow buttons are never duplicated
/// (`docs/chat.md` §1, §4a).
struct WorkSummaryView: View, Equatable {
    let turn: AssistantTurn
    var status: String?
    var statusWaits = false
    var waitsForAnswer = false
    var isStopping = false
    /// The turn's helpers: they keep it working after its reply (background delegation).
    var helpers: HelperHeadline?
    /// Full helper records for `OutcomeWorkSummary` ranking and tap-to-inspect failure navigation.
    var turnHelpers: [Helper] = []
    /// Single helper cards show the helpers and their failures; the outcome block leaves them out.
    var hidesHelperOutcome = false
    /// Pre-resolved summary passed by `AssistantTurnView` for finished collapsed turns so
    /// `OutcomeWorkSummary.resolve` runs once instead of twice; `nil` while streaming.
    var preResolvedOutcome: OutcomeWorkSummary?
    var failureBelow = false
    var teamIDForHelper: [String: String] = [:]
    var primaryTeamID: String?
    /// Whether the steps show; the reply owns it, as what it shows below depends on it.
    let isExpanded: Bool
    /// The header was tapped: open or close the steps.
    var onToggle: () -> Void = {}

    /// The header shows whether reply prose has begun, never its words: while they stream in it
    /// holds still (`.equatable()` in the reply). What `onToggle` acts on is compared here too.
    static func == (lhs: Self, rhs: Self) -> Bool {
        let lhsHasProse = !lhs.turn.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rhsHasProse = !rhs.turn.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard lhs.status == rhs.status, lhs.statusWaits == rhs.statusWaits, lhs.waitsForAnswer == rhs.waitsForAnswer,
              lhs.isStopping == rhs.isStopping, lhs.helpers == rhs.helpers,
              lhs.turnHelpers == rhs.turnHelpers, lhs.hidesHelperOutcome == rhs.hidesHelperOutcome,
              lhs.preResolvedOutcome == rhs.preResolvedOutcome,
              lhs.failureBelow == rhs.failureBelow,
              lhs.teamIDForHelper == rhs.teamIDForHelper, lhs.primaryTeamID == rhs.primaryTeamID,
              lhs.isExpanded == rhs.isExpanded, lhsHasProse == rhsHasProse else { return false }
        var left = lhs.turn, right = rhs.turn
        left.answer = ""
        right.answer = ""
        return left == right
    }
    /// Turn-header label hysteresis: holds transient working labels for at least `0.6 s` so rapid
    /// step transitions never flicker (`TurnHeaderHysteresis`, `docs/chat.md` §2, §4a).
    @State private var hysteresis = TurnHeaderHysteresis(minimumHold: Theme.Motion.turnHeaderHold)
    @State private var pendingTitle: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.motionPauseGate) private var motionPauseGate
    @Environment(\.disclosureWillToggle) private var willToggle
    @Environment(\.chatInspector) private var inspector

    private var headerState: TurnHeaderState {
        let runningFromRecords = turnHelpers.filter(\.status.isLive).count
        let finishedFromRecords = turnHelpers.filter { $0.status.isFinished }.count
        let runningCount = runningFromRecords > 0 ? runningFromRecords : (helpers?.isWorking == true ? (helpers?.count ?? 0) : 0)
        let finishedCount = finishedFromRecords > 0 ? finishedFromRecords : (helpers?.isWorking == false ? (helpers?.count ?? 0) : 0)
        return TurnHeaderState.resolve(
            turn: turn,
            status: status,
            statusWaits: statusWaits,
            waitsForAnswer: waitsForAnswer,
            isStopping: isStopping,
            runningHelpersCount: runningCount,
            finishedHelpersCount: finishedCount,
            reduceMotion: reduceMotion,
            lowPowerMode: PowerState.shared.isLowPower
        )
    }

    private var isWaiting: Bool { headerState.tone == .warning }
    private var title: String { headerState.title }
    private var shimmers: Bool { headerState.shimmers }

    private var headerTint: Color {
        if isWaiting { return Theme.warning }
        if headerState.phase == .streamingProse || (headerState.phase == .working && !shimmers) {
            return Theme.secondaryText
        }
        return Theme.tertiaryText
    }

    /// What the live words count from, shown past 10 s (`turnHeaderRunning`): the running step's own
    /// start ("Running the tests… · 12s"), or the turn's while it thinks ("Thinking… · 12s").
    private var countsFrom: Date? {
        guard headerState.phase == .working, status == nil,
              helpers?.isWorking != true, !turnHelpers.contains(where: \.status.isLive),
              let shown = hysteresis.displayedLabel, shown == title else { return nil }
        if let step = turn.runningStepStart { return step }
        return shown == String(localized: "Thinking…") ? turn.startedAt : nil
    }

    static func counting(_ title: String, since started: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(started)
        guard elapsed >= 10 else { return title }
        return "\(title) · \(WorkLine.tabularDuration(elapsed, style: .livePadded))"
    }

    private func proposeTitle(_ new: String, immediate: Bool) {
        pendingTitle?.cancel()
        let update = hysteresis.propose(new, at: .now, immediate: immediate)
        guard let wait = update.pendingWait, wait > 0 else { return }
        pendingTitle = Task {
            var remaining = wait
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(remaining + 0.005))
                guard !Task.isCancelled else { return }
                guard let nextWait = hysteresis.flush(at: .now)?.pendingWait, nextWait > 0 else { return }
                remaining = nextWait
            }
        }
    }

    private var hasSteps: Bool { !turn.steps.isEmpty || !turn.plan.isEmpty }

    /// The `terminal` and `message_agent` calls that started background processes.
    private var processSteps: [(tool: ToolActivity, id: String)] {
        turn.steps.compactMap { step in
            guard case .tool(let tool) = step, let id = tool.startedProcessID else { return nil }
            return (tool, id)
        }
    }

    private var outcomeSummary: OutcomeWorkSummary {
        preResolvedOutcome ?? OutcomeWorkSummary.resolve(turn: turn, helpers: hidesHelperOutcome ? [] : turnHelpers)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isExpanded {
                header
                // What the turn did to files: one row, the diffs a tap away (`turnChanges`).
                TurnChangesRow(turn: turn)
                VStack(alignment: .leading, spacing: 14) {
                    if !turn.plan.isEmpty {
                        PlanCard(plan: turn.plan)
                    }
                    if !turn.steps.isEmpty {
                        StepTimeline(steps: turn.steps, steers: turn.steers.filter { !$0.isWaiting })
                    }
                }
                .transition(Disclosure.transition(reduceMotion: reduceMotion))
            } else {
                let summary = outcomeSummary
                let visibleFailures = summary.failures.filter { failure in
                    if failureBelow, case .turn = failure.source { return false }
                    return true
                }
                let hasOutcomeBlock = !visibleFailures.isEmpty || !summary.refusals.isEmpty || summary.fileChanges != nil
                // Background helpers keep a turn live even after turn.isWorking turns false.
                let isLive = turn.isWorking || headerState.phase == .working
                if hasOutcomeBlock {
                    if turn.lostTrack {
                        lostHeader
                    } else if isLive {
                        // While live (or while background helpers still run), keep the turn header
                        // visible on top (still orange when waiting, still text-secondary when prose
                        // streams, shimmering while working).
                        liveHeader
                    }
                    OutcomeFirstCollapsedBlock(
                        turn: turn,
                        summary: summary,
                        visibleFailures: visibleFailures,
                        showRoutineRow: !isLive && !turn.lostTrack,
                        opensSteps: opens,
                        isExpanded: isExpanded,
                        teamIDForHelper: teamIDForHelper,
                        primaryTeamID: primaryTeamID,
                        onToggleSteps: {
                            guard opens else { return }
                            willToggle()
                            onToggle()
                        },
                        onFallbackHeader: { liveHeader }
                    )
                    if !turn.isWorking {
                        foldedAccessories
                    }
                } else {
                    header
                    if !turn.isWorking {
                        foldedAccessories
                    }
                }
            }
        }
        // Only the person's tap animates the fold. A new step fades in on its own (`StepTimeline`)
        // and the plan animates inside its card: animated here, every change that came with them
        // (a reply's text growing, a reload) animated too, and heights moved while it streamed.
        .animation(Disclosure.animation(reduceMotion: reduceMotion), value: isExpanded)
        .onDisappear { pendingTitle?.cancel() }
    }

    @ViewBuilder
    private var foldedAccessories: some View {
        // Only steps with something to keep in view: an empty one would still take the
        // stack's spacing, and a turn of a hundred tool calls left a screen of blank space.
        // Risk notes from after a steer show after it, in the reply (`foldedAttachmentGroups`).
        ForEach(turn.foldedAttachmentGroups[0]) { tool in
            ToolAttachments(tool: tool)
        }
        // The processes it started stay on their rail, folded or not (`processStep`).
        let started = processSteps
        if !started.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                // The rail runs down every step, the last one's too (`processStep`).
                ForEach(started, id: \.tool.id) { step in
                    ProcessStepLine(tool: step.tool, processID: step.id, isLast: false)
                }
            }
        }
    }

    /// Steps or usage to show: a tap opens them.
    private var opens: Bool { hasSteps || turn.usage != nil }

    @ViewBuilder private var header: some View {
        if turn.lostTrack {
            lostHeader
        } else {
            liveHeader
        }
    }

    /// The app couldn't find out by itself how a run it stopped hearing ended (`TurnRecovery`,
    /// `turnHeaderLost`, `turnHeaderLostGone`): one still line saying why instead of an endless
    /// shimmer, with Reload in it, which settles it from the stored chat (`reloadLostTurn`).
    private var lostHeader: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.tertiaryText)
                .frame(width: 14, height: 20)
                .accessibilityHidden(true)
            Text(turn.lostReason?.line ?? "")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Where VoiceOver lands reading back when the turn has no reply (`docs/chat.md` §1).
                .modifier(VoiceOverLandingTarget())
            if let conversation = inspector?.conversation {
                Button {
                    conversation.reloadLostTurn()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .font(.footnote.weight(.semibold))
                .cardButton()
                .controlSize(.small)
                .accessibilityHint("Reads the chat again to see how this reply ended")
            }
        }
        .padding(.vertical, 4)
    }

    private var liveHeader: some View {
        let glidePaused = turn.isWorking && (motionPauseGate?.isPaused == true)
        let shown = hysteresis.displayedLabel ?? title
        let from = countsFrom
        return Button {
            guard opens else { return }
            willToggle()
            onToggle()
        } label: {
            TimelineView(.periodic(from: from ?? .now, by: from != nil ? 1 : 86_400)) { context in
                let displayText = from.map { Self.counting(shown, since: $0, now: context.date) } ?? shown
                HStack(spacing: 6) {
                    TurnGlyph(isWaiting: isWaiting)
                    // One title throughout, so its words cross-fade; it ticks each second only while
                    // "Thinking…" or the running step counts.
                    TickerTitle(
                        id: shown, text: displayText,
                        shimmers: shimmers, tint: headerTint,
                        animates: !glidePaused
                    )
                    if hasSteps, !isWaiting {
                        DisclosureChevron(isOpen: isExpanded)
                            .transition(.semanticReplacement(reduceMotion: reduceMotion))
                    }
                    Spacer(minLength: 8)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
                .accessibilityLabel(displayText)
            }
            .animation(glidePaused ? nil : MotionEvent.replace.animation(reduceMotion: reduceMotion), value: turn.isWorking)
            .animation(glidePaused ? nil : MotionEvent.replace.animation(reduceMotion: reduceMotion), value: isWaiting)
            .animation(glidePaused ? nil : MotionEvent.replace.animation(reduceMotion: reduceMotion), value: hasSteps)
            .onChange(of: title, initial: true) { _, new in
                proposeTitle(new, immediate: headerState.bypassesHold)
            }
        }
        .buttonStyle(.plain)
        // Not `.disabled`: that dims the live line ("Thinking…" before any step) below its colour.
        .accessibilityRemoveTraits(opens ? [] : .isButton)
        .accessibilityHint(!hasSteps ? "" : (isExpanded ? "Hides the steps" : "Shows the steps"))
        // Where VoiceOver lands reading back when the turn has no reply (`docs/chat.md` §1).
        .modifier(VoiceOverLandingTarget())
    }
}

// MARK: - Outcome-first collapsed work (`outcomeFirstCollapsed`)

/// Collapsed work block ranked strictly by outcome (`blocks/polish-continuity.elyx#outcomeFirstCollapsed`,
/// `#neutralRefusalBlock`, `docs/chat.md` §1):
/// - Priority 1 (pending decisions) is owned by `ChatScreen`'s request dock (`ApprovalCard` /
///   `NeedsYouDock` + `outcomeCompactReviewCard`) above the composer so Allow buttons are never duplicated.
/// - Priority 2: Failures (`danger`), neutral refusals (`hand.raised` + `surface`, never red), and
///   verified file changes (`N files changed · Review`).
/// - Priority 3: Compact count for finished helpers and routine steps one tap away.
private struct OutcomeFirstCollapsedBlock<FallbackHeader: View>: View {
    let turn: AssistantTurn
    let summary: OutcomeWorkSummary
    let visibleFailures: [OutcomeWorkSummary.Failure]
    let showRoutineRow: Bool
    let opensSteps: Bool
    let isExpanded: Bool
    let teamIDForHelper: [String: String]
    let primaryTeamID: String?
    let onToggleSteps: () -> Void
    @ViewBuilder let onFallbackHeader: () -> FallbackHeader

    @Environment(\.chatInspector) private var inspector
    @Environment(\.checkpoints) private var checkpoints
    @Environment(\.helperNavigator) private var helperNavigator
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var localChangesSheet: TurnChangesTarget?

    private var isAccessibilitySize: Bool { dynamicTypeSize.isAccessibilitySize }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(visibleFailures) { failure in
                failureRow(failure)
            }
            ForEach(summary.refusals) { refusal in
                neutralRefusalBlock(refusal)
                    .transition(.neutralRefusal(reduceMotion: reduceMotion))
            }
            if let changes = summary.fileChanges {
                fileChangesRow(changes)
            }
            if showRoutineRow {
                if let routine = summary.routine {
                    routineSummaryRow(routine)
                } else if opensSteps {
                    onFallbackHeader()
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("outcomeFirstCollapsed")
        .sheet(item: $localChangesSheet) { target in
            TurnChangesSheet(target: target, changes: { _ in TurnChanges.of(turn) }, onOpenFile: nil)
        }
    }

    // MARK: Priority 2 — Failures, neutral refusals, verified file changes

    private func failureRow(_ failure: OutcomeWorkSummary.Failure) -> some View {
        let canInspect: Bool = {
            if case .helper(let helperID) = failure.source, teamIDForHelper[helperID] != nil, helperNavigator != nil {
                return true
            }
            return opensSteps
        }()
        return Button {
            if case .helper(let helperID) = failure.source,
               let teamID = teamIDForHelper[helperID],
               let helperNavigator {
                helperNavigator.openHelper(helperID, teamID)
            } else if opensSteps {
                onToggleSteps()
            }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: failure.symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.danger)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(failure.title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(failure.detail)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if canInspect {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 9)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.dangerWash, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.dangerBorder, lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .disabled(!canInspect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(failure.title). \(failure.detail)"))
        .accessibilityHint(canInspect ? "Inspects the failure" : "")
        .accessibilityIdentifier("outcomeFailureRow")
    }

    /// `neutralRefusalBlock`: strictly neutral (`hand.raised` + `surface`), never red error styling.
    private func neutralRefusalBlock(_ refusal: OutcomeWorkSummary.Refusal) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: refusal.symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(refusal.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(refusal.message)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "\(refusal.title). \(refusal.message)"))
        .accessibilityIdentifier("neutralRefusalBlock")
    }

    private func fileChangesRow(_ changes: OutcomeWorkSummary.FileChanges) -> some View {
        let hasUndo = checkpoints?.checkpoint(beforeTurn: turn.id) != nil && checkpoints?.refusal == nil
        let mainButton = Button(action: openChanges) {
            Group {
                if isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: changes.symbol)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(Theme.secondaryText)
                                .accessibilityHidden(true)
                            Text(changes.title)
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                        if !changes.subtitle.isEmpty {
                            Text(changes.subtitle)
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(2)
                        }
                        Text(changes.actionTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: changes.symbol)
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(changes.title)
                                .font(.footnote.weight(.semibold).monospacedDigit())
                                .foregroundStyle(Theme.primaryText)
                                .lineLimit(1)
                            if !changes.subtitle.isEmpty {
                                Text(changes.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(changes.actionTitle)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(changes.turnChanges.spokenSummary)
        .accessibilityHint("Shows the changed files for review")

        return Group {
            if isAccessibilitySize, hasUndo, let checkpoints {
                VStack(alignment: .leading, spacing: 8) {
                    mainButton
                    undoButton(checkpoints)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    mainButton
                    if hasUndo, let checkpoints {
                        undoButton(checkpoints)
                    }
                }
            }
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: 0.5)
        }
        // Counts follow verified edits as they land, without moving (`docs/chat.md` §4a).
        .transaction { $0.animation = nil }
        .contextMenu {
            Button("Show Changes", systemImage: "plus.forwardslash.minus", action: openChanges)
            if let inspector {
                ForEach(changes.turnChanges.files.filter { $0.change != .deleted }.prefix(8)) { file in
                    Button("Open \(file.name)", systemImage: "doc") { inspector.model.openFile(file.path) }
                }
            }
        }
        .accessibilityIdentifier("outcomeFileChangesRow")
    }

    private func undoButton(_ checkpoints: CheckpointsModel) -> some View {
        Button {
            checkpoints.undo(turnID: turn.id)
        } label: {
            Label("Undo", systemImage: "arrow.uturn.backward")
        }
        .font(.footnote.weight(.medium))
        .cardButton()
        .controlSize(.small)
        .disabled(checkpoints.chatIsWorking || !checkpoints.isOnline)
        .accessibilityHint(checkpoints.chatIsWorking ? "Undo is available when Hermes stops" : "Puts these files back and removes the turn")
        .hermesTip(UndoTip(), arrowEdge: .bottom)
        .task { await UndoTip.filesChanged.donate() }
    }

    private func openChanges() {
        if let inspector {
            inspector.model.showChanges(turn: turn.changesKey)
        } else {
            localChangesSheet = TurnChangesTarget(turnKey: turn.changesKey)
        }
    }

    // MARK: Priority 3 — Compact routine summary

    private func routineSummaryRow(_ routine: OutcomeWorkSummary.RoutineSummary) -> some View {
        let opensTeamOnly = !opensSteps && primaryTeamID != nil && helperNavigator != nil
        let canTap = opensSteps || opensTeamOnly
        return Button {
            if opensSteps {
                onToggleSteps()
            } else if let primaryTeamID, let helperNavigator {
                helperNavigator.openTeam(primaryTeamID)
            }
        } label: {
            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: routine.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                    Text(routine.line)
                        .font(.footnote.weight(.medium).monospacedDigit())
                        .foregroundStyle(Theme.tertiaryText)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if canTap {
                    DisclosureChevron(isOpen: isExpanded)
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityRemoveTraits(canTap ? [] : .isButton)
        .accessibilityLabel(routine.line)
        .accessibilityHint(opensTeamOnly ? "Opens the helper team" : (opensSteps ? (isExpanded ? "Hides the steps" : "Shows the steps") : ""))
        .accessibilityActions {
            if let primaryTeamID, let helperNavigator, opensSteps {
                Button("Open Team") { helperNavigator.openTeam(primaryTeamID) }
            }
        }
        .contextMenu {
            if let primaryTeamID, let helperNavigator {
                Button("Open Team", systemImage: "person.2") { helperNavigator.openTeam(primaryTeamID) }
            }
        }
        .modifier(VoiceOverLandingTarget())
        .accessibilityIdentifier("outcomeRoutineSummaryRow")
    }
}

/// The header's leading mark: a still sparkle, or a raised hand while waiting for you. Nothing
/// spins: the words are the turn's one live line (`docs/chat.md` §4a).
private struct TurnGlyph: View {
    let isWaiting: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if isWaiting {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.warning)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.6)))
            } else {
                Image(systemName: "sparkle")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.tertiaryText)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.6)))
            }
        }
        .frame(width: 14, height: 14)
        .motionContract(.replace, value: isWaiting)
        .accessibilityHidden(true)
    }
}

/// The header's words, cross-fading to the next (`Theme.Motion.replace`, `0.24 s`, atomic under
/// Reduce Motion; `docs/chat.md` §4a). They shimmer while the turn works and nothing streams yet,
/// and go still (`text-secondary`) the instant reply prose streams. `id` is the words without what
/// counts up, so "Thinking… · 12s" ticking to 13s changes in place with tabular digits rather than
/// fading.
private struct TickerTitle: View {
    let id: String
    let text: String
    let shimmers: Bool
    let tint: Color
    var animates = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .leading) {
            Group {
                if shimmers {
                    ShimmerText(text: text)
                } else {
                    // Still words may take a second line: a finished turn's line says what it did.
                    Text(text)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(tint)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .id(id)
            .transition(animates ? .semanticReplacement(reduceMotion: reduceMotion) : .identity)
        }
        .animation(animates ? MotionEvent.replace.animation(reduceMotion: reduceMotion) : nil, value: id)
    }
}

/// How every fold in a turn opens and closes: the height eases, the content fades in just behind
/// it and drops a few points into place; closing fades out quickly so nothing hangs over the
/// rows below. Reduce Motion: a plain fade.
enum Disclosure {
    static func animation(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .smooth(duration: 0.34)
    }

    /// `-HERMES_EXPAND_STEPS turns|all` (Debug) opens every turn, or every turn and row, for screenshots.
    static func debugOpens(_ level: String) -> Bool {
        #if DEBUG
        switch UserDefaults.standard.string(forKey: "HERMES_EXPAND_STEPS") {
        case "all": return true
        case let value?: return value == level
        case nil: return false
        }
        #else
        return false
        #endif
    }

    static func transition(reduceMotion: Bool) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -6)).animation(.smooth(duration: 0.3).delay(0.05)),
            removal: .opacity.animation(.easeOut(duration: 0.12))
        )
    }
}

/// Called just before a fold in the transcript opens or closes, so the transcript keeps what was
/// tapped in place instead of anchoring the change to the bottom. Always equal: swapping it in
/// must not redraw every row that reads it.
struct DisclosureAction: Equatable {
    var action: @MainActor () -> Void = {}

    @MainActor func callAsFunction() { action() }

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var disclosureWillToggle = DisclosureAction()
    /// The chat's folds (`DisclosureState`); nil outside a chat, where a row keeps its own.
    @Entry var disclosures: DisclosureState? = nil
}

/// Which folds in a chat are open (turns, steps, change cards), kept by the chat rather than by
/// each row's view. A row's view goes and comes back when the reply hands over to its stored rows,
/// a reload rebuilds them or the page window moves: a fold kept there closed itself, or another
/// row's opened. Keyed by Hermes's call ids, the same live, stored and cached. Only a tap changes it.
@MainActor @Observable
final class DisclosureState {
    /// One observed box per fold, so a tap redraws the row it belongs to and nothing else: with
    /// one dictionary for every fold, opening one redrew every reply in the chat, inside the
    /// tap's animation.
    @ObservationIgnored private var folds: [String: Fold] = [:]

    @MainActor @Observable
    final class Fold {
        /// The person's choice for a turn, if they made one.
        var turn: Bool?
        /// A step, run or change card the person opened.
        var isOpen = false
    }

    private func fold(_ key: String) -> Fold {
        if let fold = folds[key] { return fold }
        let fold = Fold()
        folds[key] = fold
        return fold
    }

    /// The person's choice for a turn, if they made one.
    func turn(_ key: String) -> Bool? { fold(key).turn }

    func setTurn(_ key: String, open isOpen: Bool) { fold(key).turn = isOpen }

    func isOpen(_ key: String) -> Bool { fold(key).isOpen }

    func toggle(_ key: String) { fold(key).isOpen.toggle() }
}

/// A chevron that turns rather than swaps: right when closed, down when open.
private struct DisclosureChevron: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(Theme.tertiaryText)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .accessibilityHidden(true)
    }
}

/// The steps on a rail, one compact row each; a row opens to its details. Three or more of the
/// same tool in a row fold into one row ("Ran 6 commands") that opens to those steps, so a long
/// turn reads as a handful of lines. Consecutive subagents share one row.
private struct StepTimeline: View {
    let steps: [AssistantStep]
    /// Where Hermes read the person's steers (`steerStep`).
    var steers: [SteerNote] = []

    enum Entry: Identifiable {
        case step(AssistantStep)
        /// A call that started a background process: its step shows the process.
        case process(ToolActivity, id: String)
        case run([ToolActivity])
        case subagents([SubagentActivity])
        case steer(SteerNote, index: Int)

        var id: String {
            switch self {
            case .step(let step): step.id
            case .process(let tool, _): tool.id
            case .run(let tools): "run-" + (tools.first?.id ?? "")
            case .subagents(let agents): "agents-" + (agents.first?.id ?? "")
            case .steer(_, let index): "steer-\(index)"
            }
        }
    }

    /// The steps with each steer where it was read; runs don't fold across a steer.
    static func entries(_ steps: [AssistantStep], steers: [SteerNote]) -> [Entry] {
        guard !steers.isEmpty else { return entries(steps) }
        var result: [Entry] = []
        var start = 0
        for (index, steer) in steers.enumerated() {
            let end = min(max(steer.afterStep, start), steps.count)
            result += entries(Array(steps[start..<end]))
            result.append(.steer(steer, index: index))
            start = end
        }
        result += entries(Array(steps[start...]))
        return result
    }

    static let runThreshold = 3

    static func entries(_ steps: [AssistantStep]) -> [Entry] {
        var entries: [Entry] = []
        var pending: [ToolActivity] = []
        func flush() {
            if pending.count >= runThreshold {
                entries.append(.run(pending))
            } else {
                entries += pending.map { .step(.tool($0)) }
            }
            pending = []
        }
        for step in steps {
            switch step {
            case .tool(let tool) where tool.startedProcessID != nil:
                flush()
                entries.append(.process(tool, id: tool.startedProcessID ?? ""))
            case .tool(let tool) where tool.name == "browser_vault":
                // Signing in, a code, a card: each says what happened, never folded into a run
                // (`docs/web.md` §4).
                flush()
                entries.append(.step(step))
            case .tool(let tool):
                if let last = pending.last, ToolRunLine.kind(of: last.name) != ToolRunLine.kind(of: tool.name) {
                    flush()
                }
                pending.append(tool)
            case .subagent(let agent):
                flush()
                if case .subagents(var agents)? = entries.last {
                    agents.append(agent)
                    entries[entries.count - 1] = .subagents(agents)
                } else {
                    entries.append(.subagents([agent]))
                }
            default:
                flush()
                entries.append(.step(step))
            }
        }
        flush()
        return entries
    }

    var body: some View {
        let entries = Self.entries(steps, steers: steers)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let isLast = index == entries.count - 1
                Group {
                switch entry {
                case .step(.tool(let tool)):
                    ToolStepLine(tool: tool, isLast: isLast)
                case .process(let tool, let id):
                    ProcessStepLine(tool: tool, processID: id, isLast: isLast)
                case .step(.reasoning(_, let text)):
                    ReasoningLine(text: text, isLast: isLast)
                case .step(.narration(_, let text)):
                    NarrationLine(text: text, isLast: isLast)
                case .step(.subagent):
                    EmptyView()
                case .run(let tools):
                    ToolRunLine(tools: tools, isLast: isLast)
                case .subagents(let agents):
                    SubagentsRow(agents: agents, isLast: isLast)
                case .steer(let note, _):
                    SteerStepLine(text: note.text, isLast: isLast)
                }
                }
                // A step that starts fades in by itself; the rows around it don't animate with it.
                .transition(.opacity.animation(.smooth(duration: 0.25)))
            }
        }
    }
}

/// Where Hermes picked up a steer (`steerStep`): an ink node, "Read your note" and the note.
private struct SteerStepLine: View {
    let text: String
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rail(isLast: isLast) {
                Image(systemName: FollowUpMode.steer.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.inkForeground)
                    .frame(width: 26, height: 26)
                    .background(Theme.ink, in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Read your note")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                // The note's own words; its quotes show on its bubble.
                Text("“\(QuotedReply.parse(text)?.message ?? text)”")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(3)
            }
            .padding(.top, 3)
            .padding(.bottom, isLast ? 0 : 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

extension AssistantTurn {
    /// The step before position `index`, as its row names it: what a steer was read after.
    func stepTitle(before index: Int) -> String? {
        guard index > 0, index <= steps.count else { return nil }
        for step in steps[..<index].reversed() {
            switch step {
            case .tool(let tool):
                if tool.status == .failed, tool.name == "terminal" { return String(localized: "Command failed") }
                return ToolDescriptor.describe(tool.name).doneTitle
            case .subagent:
                return String(localized: "Worked with subagents")
            case .reasoning:
                return String(localized: "Thought")
            case .narration:
                continue
            }
        }
        return nil
    }
}

/// One rail position: the node (or a small dot for narration) with the line to the next step.
private struct Rail<Node: View>: View {
    let isLast: Bool
    var width: CGFloat = 26
    var topPadding: CGFloat = 0
    @ViewBuilder let node: Node

    var body: some View {
        VStack(spacing: 0) {
            node
                .padding(.top, topPadding)
            if !isLast {
                Rectangle()
                    .fill(Theme.hairline)
                    .frame(width: 1.5)
                    .frame(minHeight: 8, maxHeight: .infinity)
            }
        }
        .frame(width: width)
    }
}

private struct StepNode: View {
    let symbol: String
    var status: ToolActivity.Status = .succeeded
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            Circle()
                .fill(status == .failed ? Theme.dangerTint : Theme.surface)
            if status != .failed {
                Circle().strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            // A running step shows its tool's glyph too: nothing spins, the turn header is the
            // turn's one live line (`docs/chat.md` §4a).
            Image(systemName: status == .failed ? "xmark" : symbol)
                .font(.system(size: size * 0.46, weight: .medium))
                .foregroundStyle(status == .failed ? Theme.danger : Theme.secondaryText)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One step on the rail: its node, a title line (with the time, counting up while it runs, and a
/// chevron) and a one-line preview. Tapping opens what's behind it; `accessory` (a risk note, a failure line) stays in
/// view either way.
private struct StepLine<Accessory: View, Details: View>: View {
    let symbol: String
    var status: ToolActivity.Status = .succeeded
    let title: String
    var preview: String?
    var monospacedPreview = false
    var trailing: String?
    var trailingIsAlert = false
    /// When the running step began: its time counts up in place of `trailing`.
    var runningSince: Date?
    let isLast: Bool
    var compact = false
    let hasDetails: Bool
    /// What the chat remembers this row open by (`DisclosureState`); nil keeps it here.
    var disclosureKey: String?
    @ViewBuilder let accessory: () -> Accessory
    @ViewBuilder let details: () -> Details

    @State private var localOpen = Disclosure.debugOpens("all")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.disclosureWillToggle) private var willToggle
    @Environment(\.disclosures) private var disclosures

    private var isOpen: Bool {
        guard let disclosureKey, let disclosures else { return localOpen }
        return disclosures.isOpen(disclosureKey) || Disclosure.debugOpens("all")
    }

    private func toggle() {
        if let disclosureKey, let disclosures {
            disclosures.toggle(disclosureKey)
        } else {
            localOpen.toggle()
        }
    }

    private var nodeSize: CGFloat { compact ? 20 : 26 }

    var body: some View {
        HStack(alignment: .top, spacing: compact ? 8 : 10) {
            Rail(isLast: isLast, width: nodeSize) { StepNode(symbol: symbol, status: status, size: nodeSize) }
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    willToggle()
                    withAnimation(Disclosure.animation(reduceMotion: reduceMotion)) { toggle() }
                } label: {
                    summary
                }
                .buttonStyle(.plain)
                .disabled(!hasDetails)
                .accessibilityElement(children: .combine)
                .accessibilityHint(hasDetails ? (isOpen ? "Hides the details" : "Shows the details") : "")
                accessory()
                if isOpen {
                    details()
                        .transition(Disclosure.transition(reduceMotion: reduceMotion))
                }
            }
            .padding(.top, compact ? 1 : 3)
            .padding(.bottom, isLast ? 0 : (compact ? 10 : 12))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(compact ? .footnote.weight(.medium) : .subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let runningSince {
                    TimelineView(.periodic(from: runningSince, by: 1)) { context in
                        Text(Formatting.duration(context.date.timeIntervalSince(runningSince)))
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(Theme.tertiaryText)
                    }
                } else if let trailing {
                    Text(trailing)
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(trailingIsAlert ? Theme.danger : Theme.tertiaryText)
                }
                if hasDetails {
                    DisclosureChevron(isOpen: isOpen)
                }
            }
            if let preview, !preview.isEmpty {
                Text(preview)
                    .font(monospacedPreview ? .caption.monospaced() : .footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

extension StepLine where Accessory == EmptyView {
    init(
        symbol: String, status: ToolActivity.Status = .succeeded, title: String, preview: String? = nil,
        monospacedPreview: Bool = false, trailing: String? = nil, runningSince: Date? = nil, isLast: Bool, compact: Bool = false,
        hasDetails: Bool, disclosureKey: String? = nil, @ViewBuilder details: @escaping () -> Details
    ) {
        self.init(
            symbol: symbol, status: status, title: title, preview: preview, monospacedPreview: monospacedPreview,
            trailing: trailing, runningSince: runningSince, isLast: isLast, compact: compact, hasDetails: hasDetails, disclosureKey: disclosureKey,
            accessory: { EmptyView() }, details: details
        )
    }
}

/// Collapses whitespace and newlines for a one-line preview.
private func oneLine(_ text: String?) -> String? {
    guard let text else { return nil }
    let line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.joined(separator: " ")
    return line.isEmpty ? nil : line
}

private struct ReasoningLine: View {
    let text: String
    let isLast: Bool

    var body: some View {
        StepLine(symbol: "brain", title: String(localized: "Thought"), preview: oneLine(text), isLast: isLast, hasDetails: true) {
            Text(text)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What the agent said between tool calls: its own words, so they stay readable on the rail.
private struct NarrationLine: View {
    let text: String
    let isLast: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rail(isLast: isLast, topPadding: 8) {
                Circle()
                    .fill(Theme.placeholderText)
                    .frame(width: 7, height: 7)
                    .frame(width: 26)
                    .padding(.bottom, 4)
            }
            MarkdownView(text: text, tone: .secondary)
                .equatable()
                .environment(\.markdownBodyFont, Theme.Typography.compactMessage)
                .padding(.bottom, isLast ? 0 : 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A tool call as one row: its title (present tense while it runs), the time, and what it worked
/// on. A failure line and a risk note stay in view; the command, output, diff and results open
/// with a tap.
private struct ToolStepLine: View {
    let tool: ToolActivity
    let isLast: Bool
    var compact = false

    private var descriptor: ToolDescriptor { ToolDescriptor.describe(tool.name) }
    private var isSearch: Bool { !tool.searchResults.isEmpty || tool.name == "web_search" }
    /// Browser and Passwords steps say the site and where a login came from (`docs/web.md` §4).
    private var web: WebStep? { WebStep.describe(name: tool.name, arguments: tool.arguments, result: tool.result, isRunning: tool.status == .running) }

    private var title: String {
        if let web { return web.title }
        switch tool.status {
        case .running: return descriptor.activeTitle
        case .succeeded: return descriptor.doneTitle
        case .failed: return tool.name == "terminal" ? String(localized: "Command failed") : descriptor.doneTitle
        }
    }

    /// A "no" from the person (not filled, not saved) is a quiet note, not a failure.
    private var status: ToolActivity.Status {
        web?.declined == true ? .succeeded : tool.status
    }

    var body: some View {
        let web = web
        StepLine(
            symbol: web?.symbol ?? descriptor.symbol, status: status, title: title,
            preview: web.map { $0.preview } ?? oneLine(tool.preview), monospacedPreview: web.map(\.previewIsAddress) ?? !isSearch,
            trailing: tool.status == .running ? nil : durationText, trailingIsAlert: status == .failed,
            runningSince: tool.status == .running ? tool.startedAt : nil, isLast: isLast, compact: compact, hasDetails: tool.hasDetails, disclosureKey: "step:\(tool.id)"
        ) {
            if let failure = web?.failure {
                Text(failure)
                    .font(.footnote)
                    .foregroundStyle(web?.declined == true ? Theme.secondaryText : Theme.danger)
                    .lineLimit(3)
            } else if tool.status == .failed, let line = failureLine {
                Text(line)
                    .font(.footnote)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
            if let risk = tool.risk {
                RiskNote(risk: risk)
            }
        } details: {
            ToolDetails(tool: tool)
        }
    }

    private var durationText: String? {
        let time = tool.duration.map { Formatting.duration($0) }
        if tool.status == .failed, let code = tool.commandOutput?.exitCode, code != 0 {
            return [String(localized: "exit \(code)"), time].compactMap { $0 }.joined(separator: " · ")
        }
        return time
    }

    private var failureLine: String? {
        let text = tool.commandOutput?.lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? tool.result
        return text.map { String($0.prefix(200)) }
    }
}

/// A background process this turn started (`processStep`, `docs/background-processes.md` §4), in
/// place of the call that started it: its name, the live state, the command and its latest line.
/// Tap: the Terminal on this process. Long-press: Copy Command, Copy Output, Stop.
private struct ProcessStepLine: View {
    let tool: ToolActivity
    let processID: String
    let isLast: Bool

    @Environment(\.chatInspector) private var inspector
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var conversation: ConversationModel? { inspector?.conversation }
    private var process: BackgroundProcess? { conversation?.processes.first { $0.id == processID } }
    private var command: String { process?.shownCommand ?? ProcessNaming.clean(tool.startedCommand ?? "") }
    private var name: String {
        if let message { return String(localized: "Message to \(message.name(botName: { conversation?.botTitle($0) }))") }
        return process?.name ?? tool.startedProcessName ?? ProcessNaming.name(for: tool.startedCommand ?? "", botName: { conversation?.botTitle($0) })
    }

    /// A message to another Bot: the step shows what it said and what came back, not a command.
    private var message: BotMessageStep? { BotMessageStep(tool) }

    /// The answer to a message: the reply Hermes carried back when its delivery finished, else the
    /// Bot's own message in this chat after it.
    private var answer: (text: String, failed: Bool)? {
        guard let message, let rows = conversation?.rows else { return nil }
        switch TranscriptBuilder.finished(process: processID, in: rows)?.answer {
        case .replied(let text)?: return (text, false)
        case .failed(let reason)?: return (reason, true)
        case nil: break
        }
        if let error = message.error { return (error, true) }
        if let reply = message.reply(in: rows, sentBy: tool.id) { return (reply.text, false) }
        // The delivery failed before its notice came: why, in plain words, from its output.
        if process?.state == .failed, let reason = latest { return (reason, true) }
        return nil
    }

    /// No process here: the gateway no longer lists it (or never got asked).
    private var state: BackgroundProcess.State? {
        if let process { return process.state }
        return conversation?.processTracker.hasListed == true ? .ended : nil
    }

    private var latest: String? {
        process?.latestLine(botName: { conversation?.botTitle($0) })
    }

    /// A message's state in words: "Replied · 4 min", "Waiting · 2 min", "Not delivered"
    /// (`processStepMessage`), in place of its delivery process's own.
    private var delivery: BotMessageStep.Delivery? {
        guard message != nil else { return nil }
        let answer = answer
        return BotMessageStep.delivery(state: state, replied: answer?.failed == false, failed: answer?.failed == true)
    }

    private var failed: Bool { delivery == .notDelivered || (delivery == nil && state == .failed) }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rail(isLast: isLast) { node }
            VStack(alignment: .leading, spacing: 6) {
                // Only a running process's time changes; an idle chat doesn't wake for the others.
                TimelineView(.periodic(from: .now, by: state == .running ? 15 : 86_400)) { context in
                    titleRow(now: context.date)
                }
                snippet
            }
            .padding(.top, 3)
            .padding(.bottom, 14)
        }
        .contentShape(Rectangle())
        .onTapGesture { inspector?.model.openTerminal(processID) }
        .contextMenu { menu }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: state)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(spoken))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Show Output")) { inspector?.model.openTerminal(processID) }
        .accessibilityAction(named: Text("Copy Command")) { Pasteboard.copy(command) }
        .accessibilityActions {
            if process?.isRunning == true {
                Button("Stop") { conversation?.stopProcess(processID) }
            }
        }
    }

    private var node: some View {
        ZStack {
            Circle().fill(failed ? Theme.dangerTint : Theme.surface)
            if !failed {
                Circle().strokeBorder(Theme.hairline, lineWidth: 0.5)
            }
            Image(systemName: failed ? "xmark" : message != nil ? "bubble.left.and.text.bubble.right" : "terminal")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(failed ? Theme.danger : Theme.secondaryText)
                .contentTransition(.opacity)
        }
        .frame(width: 26, height: 26)
        .accessibilityHidden(true)
    }

    private func titleRow(now: Date) -> some View {
        HStack(spacing: 6) {
            Text(name)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let delivery {
                switch delivery {
                case .waiting:
                    StatusDot(color: Theme.placeholderText)
                        .frame(width: 13, height: 13)
                case .replied:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.success)
                case .notDelivered:
                    EmptyView()
                }
                Text(BotMessageStep.stateLabel(delivery, duration: process?.duration(now: now)))
                    .font(.footnote)
                    .foregroundStyle(delivery == .notDelivered ? Theme.danger : Theme.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.opacity)
            } else if let state {
                ProcessStateGlyph(state: state)
                Text(process?.stateLabel(now: now, gateway: conversation?.gatewayName) ?? String(localized: "Ended"))
                    .font(.footnote)
                    .foregroundStyle(state == .failed ? Theme.danger : Theme.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                    .contentTransition(.opacity)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Theme.tertiaryText)
                .accessibilityHidden(true)
        }
    }

    /// Under the title row only what has something to read: a finished step never shows an empty
    /// box (`ProcessSnippet`, `BotMessageStep.showsBody`).
    @ViewBuilder private var snippet: some View {
        if let message {
            let answer = answer
            if message.showsBody(hasAnswer: answer != nil, delivery: delivery) {
                messageSnippet(message, answer: answer)
            }
        } else {
            let snippet = ProcessSnippet(command: command, latest: latest)
            if !snippet.isEmpty {
                commandSnippet(snippet)
            }
        }
    }

    /// What the message said, a few lines with Show More, and under a hairline the answer, or
    /// while it waits a still line saying where it will show (`processStepMessage`). Without the
    /// words, the answer opens the box, with no hairline over nothing.
    private func messageSnippet(_ message: BotMessageStep, answer: (text: String, failed: Bool)?) -> some View {
        let name = message.name(botName: { conversation?.botTitle($0) })
        return VStack(alignment: .leading, spacing: 6) {
            if !message.text.isEmpty {
                ExpandableText(text: message.text, markdown: true, lines: 3)
            }
            if let answer {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: answer.failed ? "exclamationmark.triangle" : "arrowshape.turn.up.left")
                            .font(.system(size: 12))
                            .accessibilityHidden(true)
                        Text(answer.failed ? String(localized: "Not delivered") : String(localized: "\(name) replied"))
                            .font(Theme.Typography.caption.weight(.semibold))
                    }
                    .foregroundStyle(answer.failed ? Theme.danger : Theme.secondaryText)
                    ExpandableText(text: answer.text, markdown: !answer.failed, lines: 3, tone: answer.failed ? .secondary : .primary)
                }
                .padding(.top, message.text.isEmpty ? 0 : 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .top) {
                    if !message.text.isEmpty {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                }
            } else if delivery == .waiting {
                // Still: the turn's header is the one live line, and this turn may be long done.
                Text("No reply yet. \(name)'s answer shows here when it comes.")
                    .font(Theme.Typography.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func commandSnippet(_ snippet: ProcessSnippet) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let command = snippet.command {
                Text(verbatim: "$ " + command)
                    .foregroundStyle(Theme.tertiaryText)
            }
            if let latest = snippet.latest {
                Text(verbatim: latest)
                    .foregroundStyle(state == .failed ? Theme.danger : Theme.secondaryText)
            }
        }
        .font(Theme.Typography.code)
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private var menu: some View {
        Button("Copy Command", systemImage: "doc.on.doc") { Pasteboard.copy(command) }
        // The output is read when copied, not while the menu is built (the step would redraw for it).
        Button("Copy Output", systemImage: "text.alignleft") {
            Pasteboard.copy(conversation?.processTracker[processID]?.output.text ?? "")
        }
        .disabled(latest == nil)
        if process?.isRunning == true {
            Button("Stop", systemImage: "stop.fill", role: .destructive) { conversation?.stopProcess(processID) }
        }
    }

    /// "Release build, running for 3 minutes, make release, latest: Signing Hermes.app" (§9).
    private var spoken: String {
        var parts = [name]
        if let delivery {
            // "Message to Ada, replied, <words>, reply: <reply>" (`processStepMessage`).
            switch delivery {
            case .waiting: parts.append(String(localized: "waiting for a reply"))
            case .replied: parts.append(String(localized: "replied"))
            case .notDelivered: parts.append(String(localized: "not delivered"))
            }
        } else if let process {
            let time = process.duration().map(BackgroundProcess.spokenDuration)
            switch process.state {
            case .running:
                parts.append(process.isStopping ? String(localized: "stopping") : time.map { String(localized: "running for \($0)") } ?? String(localized: "running"))
            case .finished: parts.append(time.map { String(localized: "finished after \($0)") } ?? String(localized: "finished"))
            case .failed:
                // "Didn't start" or "Lost when Studio restarted" before an exit code (§8.5 process.failed).
                if process.shortFailure != nil {
                    parts.append(process.stateLabel(gateway: conversation?.gatewayName))
                } else {
                    parts.append(process.exitCode.map { String(localized: "failed with exit code \($0)") } ?? String(localized: "failed"))
                }
            case .stopped: parts.append(time.map { String(localized: "stopped after \($0)") } ?? String(localized: "stopped"))
            case .ended: parts.append(String(localized: "ended"))
            }
        } else if state == .ended {
            parts.append(String(localized: "ended"))
        }
        if let message {
            if !message.text.isEmpty { parts.append(BotMentions.stripMarkdown(message.text)) }
            if let answer { parts.append(answer.failed ? answer.text : String(localized: "reply: \(BotMentions.stripMarkdown(answer.text))")) }
            return parts.joined(separator: ", ")
        }
        if !command.isEmpty { parts.append(command) }
        if let latest { parts.append(String(localized: "latest: \(latest)")) }
        return parts.joined(separator: ", ")
    }
}

/// Three or more calls of one tool in a row, as one row that opens to them.
private struct ToolRunLine: View {
    let tools: [ToolActivity]
    let isLast: Bool

    /// Tools that read as the same kind of step share a run (a command and reading its terminal).
    static func kind(of name: String) -> String {
        ToolDescriptor.describe(name).symbol
    }

    private var descriptor: ToolDescriptor { ToolDescriptor.describe(tools.first?.name ?? "") }
    private var isRunning: Bool { tools.contains { $0.status == .running } }
    private var failures: Int { tools.filter { $0.status == .failed }.count }

    private var title: String {
        let count = tools.count
        let kind = Self.kind(of: tools.first?.name ?? "")
        guard isRunning else { return ToolDescriptor.doneTitle(symbol: kind, count: count) ?? "\(descriptor.doneTitle) · \(count)×" }
        switch kind {
        case "terminal": return String(localized: "Running commands · \(count)")
        case "doc.text": return String(localized: "Reading files · \(count)")
        case "pencil.line": return String(localized: "Editing files · \(count)")
        case "square.and.pencil": return String(localized: "Writing files · \(count)")
        case "globe": return String(localized: "Searching the web · \(count)")
        case "doc.richtext": return String(localized: "Reading pages · \(count)")
        case "doc.text.magnifyingglass": return String(localized: "Searching files · \(count)")
        default: return "\(descriptor.activeTitle) · \(count)"
        }
    }

    private var duration: String? {
        let total = tools.compactMap(\.duration).reduce(0, +)
        return total > 0 ? Formatting.duration(total) : nil
    }

    var body: some View {
        StepLine(
            symbol: descriptor.symbol, status: isRunning ? .running : .succeeded, title: title,
            preview: oneLine((tools.last(where: { $0.status == .running }) ?? tools.last)?.preview),
            monospacedPreview: Self.kind(of: tools.first?.name ?? "") != "globe",
            trailing: isRunning ? nil : duration,
            runningSince: isRunning ? tools.compactMap { $0.status == .running ? $0.startedAt : nil }.min() : nil,
            isLast: isLast, hasDetails: true,
            disclosureKey: tools.first.map { "run:\($0.id)" }
        ) {
            if failures > 0 {
                Text(failures == 1 ? String(localized: "1 failed") : String(localized: "\(failures) failed"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.danger)
            }
        } details: {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
                    ToolStepLine(tool: tool, isLast: index == tools.count - 1, compact: true)
                }
            }
            .padding(.top, 2)
        }
    }
}

/// Behind a tool row: the whole command or arguments, then whatever the call produced.
private struct ToolDetails: View {
    let tool: ToolActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            let output = tool.commandOutput
            // The output block opens with the command itself; without one, show it here in full.
            if output == nil || output?.lines.isEmpty == true, let preview = tool.detailsPreview {
                Text(preview)
                    .font(Theme.Typography.code)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(12)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            if let diff = tool.displayDiff {
                DiffCard(path: tool.filePath ?? tool.preview ?? "file", diff: diff, disclosureKey: "diff:\(tool.id)")
            }
            if let output, !output.lines.isEmpty {
                OutputBlock(output: output, command: tool.preview)
            }
            let results = tool.searchResults
            if !results.isEmpty {
                SearchResultsCard(results: results)
            } else if output == nil, tool.displayDiff == nil, !WebStep.hidesArguments(tool.name),
                      let result = tool.result?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty {
                // Never for typing or Passwords: their results carry usernames (`docs/web.md` §4.1).
                Text(String(result.prefix(600)))
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(8)
                    .textSelection(.enabled)
            }
        }
    }
}

/// "Delegated to subagents": each task's goal and how it's going, in one box.
private struct SubagentsRow: View {
    let agents: [SubagentActivity]
    let isLast: Bool

    private var status: ToolActivity.Status {
        if agents.contains(where: { $0.status == .running }) { return .running }
        return agents.contains(where: { $0.status == .failed }) ? .failed : .succeeded
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Rail(isLast: isLast) { StepNode(symbol: "person.2", status: status == .failed ? .succeeded : status) }
            VStack(alignment: .leading, spacing: 8) {
                Text(agents.count == 1 ? "Delegated to a subagent" : "Delegated to subagents")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(agents) { agent in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Group {
                                switch agent.status {
                                // Still while it runs: the turn header is the one live line.
                                case .running: Image(systemName: "circle.dotted").foregroundStyle(Theme.tertiaryText)
                                case .succeeded: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                                case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.danger)
                                }
                            }
                            .font(.system(size: 13))
                            .frame(width: 14, height: 14)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.goal)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondaryText)
                                if let summary = agent.summary, !summary.isEmpty, agent.status != .running {
                                    Text(summary)
                                        .font(.caption)
                                        .foregroundStyle(Theme.tertiaryText)
                                        .lineLimit(3)
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            }
            .padding(.top, 3)
            .padding(.bottom, isLast ? 0 : 14)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// What a folded turn keeps in view: a risk note. Its changes are the Changes row; the rest
/// (commands, output, results, each edit's diff) is in the steps.
struct ToolAttachments: View {
    let tool: ToolActivity

    var body: some View {
        if tool.status != .running, let risk = tool.risk {
            RiskNote(risk: risk)
        }
    }
}

/// "Branch into a new chat", as a value that stays equal while it targets the same
/// conversation (a closure never compares equal and would re-render every row).
/// What a reply's actions act on. Holds the conversation, not fresh closures, so finished turns
/// compare equal and don't re-render while another reply streams.
struct BranchAction: Equatable {
    let conversation: ConversationModel
    var itemID: String?
    /// The newest reply: Try Again reruns it.
    var isLatest = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.conversation === rhs.conversation && lhs.itemID == rhs.itemID && lhs.isLatest == rhs.isLatest
    }

    func callAsFunction() {
        if let itemID, conversation.canBranchFromPoint {
            conversation.branch(at: .through(itemID))
        } else {
            conversation.branch()
        }
    }

    func tryAgain(with model: ModelSelection? = nil) {
        if let model { conversation.pickModel(model) }
        conversation.retryLastMessage()
    }

    var models: [(ModelSelection, String)] {
        guard let options = conversation.workspace?.modelOptions else { return [] }
        return options.usableProviders.flatMap { provider in
            (provider.featuredModels ?? Array(provider.models.prefix(4))).map {
                (ModelSelection(provider: provider.slug, model: $0), "\(ModelNames.display($0)) · \(provider.name)")
            }
        }
        .prefix(8)
        .map { $0 }
    }
}

/// While a reply streams, a bold or code span that has opened but not closed yet would show its
/// raw markers (`**`, a backtick) until the rest arrives; shown closed, it reads as it will.
enum StreamingMarkdown {
    /// Runs on every redraw of a streaming reply: it reads only the last paragraph, and hands
    /// back the text itself when that needs nothing closed, as it mostly doesn't.
    static func displayed(_ text: String) -> String {
        // Inside an open code block the text is code already.
        guard text.countBytes("```") % 2 == 0 else { return text }
        let start = lastParagraphStart(text)
        let tail = text[start...]
        var paragraph = String(tail)
        // Half of a "**" that has just arrived.
        if paragraph.hasSuffix("*"), !paragraph.hasSuffix("**"), !paragraph.hasSuffix(" *"), paragraph.count > 1 {
            paragraph.removeLast()
        }
        let spans = paragraph.replacingOccurrences(of: "```", with: "")
        let opensCode = spans.filter { $0 == "`" }.count % 2 == 1
        // Counted in bytes, unless a combining mark could make a "*" part of another character:
        // then by character, as the text is drawn.
        let opensBold = !opensCode && (spans.utf8.allSatisfy { $0 < 0x80 }
            ? spans.countBytes("**") % 2 == 1
            : spans.components(separatedBy: "**").count % 2 == 0)
        if opensCode {
            if paragraph.hasSuffix("`") {
                paragraph.removeLast() // only just opened: nothing to show in it yet
            } else {
                paragraph += "`"
            }
        } else if opensBold {
            if paragraph.hasSuffix("**") {
                paragraph.removeLast(2)
            } else {
                // A closer must touch the text before it to close anything.
                while paragraph.last?.isWhitespace == true { paragraph.removeLast() }
                paragraph += "**"
            }
        }
        return paragraph == tail ? text : String(text[..<start]) + paragraph
    }

    /// Just past the last blank line ("\n\n"), read back from the end byte by byte. A "\n" that
    /// ends a "\r\n" is one character with it, so it doesn't start a blank line.
    private static func lastParagraphStart(_ text: String) -> String.Index {
        let utf8 = text.utf8
        var cursor = utf8.endIndex
        var newlineAfter = false
        while cursor > utf8.startIndex {
            let at = utf8.index(before: cursor)
            let isNewline = utf8[at] == UInt8(ascii: "\n")
            if isNewline, newlineAfter,
               at == utf8.startIndex || utf8[utf8.index(before: at)] != UInt8(ascii: "\r") {
                return utf8.index(at, offsetBy: 2)
            }
            newlineAfter = isNewline
            cursor = at
        }
        return text.startIndex
    }
}
