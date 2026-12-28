import HermesKit
import SwiftUI
#if os(macOS)
import QuartzCore
#endif

/// The scrolling conversation, following new output while the reader is at the end.
///
/// The rows sit in a plain stack, measured exactly, so the content height holds still and the end
/// is exactly where it is. (A lazy stack swapped estimated and measured heights near the bottom,
/// by hundreds of points a frame, which threw the view past the end into an empty screen.) The
/// stack holds a window of the chat's rows (`firstShownKey`, `lastShownKey`), not all of them:
/// every row held costs every frame of a scroll (`TranscriptWindow`, `docs/chat.md` §4).
///
/// Following is explicit: while the reader is at the end, any change of the content or the
/// composer eases the view to the new end. Scrolling up stops it; the arrow resumes.
///
/// Sending reads like a new page: your message glides up to just under the top bar and the reply
/// fills in below it, from its first line. Nothing chases the reply down the screen; when it runs
/// past the bottom, the arrow says there's more. Until the reply fills the screen, blank room
/// after it (`runway`) is what lets the message sit at the top. With Keep chat at bottom when
/// sending on, the chat stays at its end instead and follows the reply (`SendScroll`).
struct TranscriptView: View {
    let conversation: ConversationModel
    let workspace: BotWorkspace
    /// A tap on the chat itself (not its arrow back to the latest), while the keyboard is up.
    var onTap: (() -> Void)?

    @State private var position = ScrollPosition(edge: .bottom)
    /// The view keeps to the latest. Only the person scrolling away turns this off: a big block
    /// arriving at once (a table, code) can put the bottom out of reach for a moment, and that
    /// mustn't stop the chat following the reply.
    @State private var isFollowing = true
    /// The person is dragging or flicking the transcript.
    @State private var isScrolledByHand = false
    /// The newest turn's message, which sending put at the top: the turn is read from there.
    @State private var anchorKey: String?
    /// The view holds `anchorKey` where it is instead of following the reply.
    @State private var holdsTurn = false
    /// Blank room after the newest turn, so its message can sit at the top while the reply is
    /// shorter than the screen. Only the end of the chat draws it (`TranscriptEnd`): it changes
    /// with each word of a short reply, and as the transcript's state it redrew the whole list.
    @State private var runwayRoom = RunwayRoom()
    private var runway: CGFloat { runwayRoom.height }
    /// From sending until the message is at the top: the chat's decorative loops (the reply's
    /// shimmer, faces) hold still, so the glide has the main thread to itself. Kept in a gate
    /// observed only by those loops so starting/ending the glide never invalidates `TranscriptView`
    /// or every past reply's `ReplyEnvironment.Look`.
    @State private var glidePause = MotionPauseGate()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Read in callbacks, never drawn: kept out of SwiftUI state, or every scroll frame and every
    /// streamed word would redraw the whole transcript.
    @State private var edge = EdgeTracker()
    /// An opened chat stays out of sight for its first frame, until it's at the bottom, rather
    /// than visibly jumping as rows get measured. A chat that appears because you just sent (or a
    /// reply is running) shows at once.
    @State private var settled: Bool
    /// A fold was just tapped: what was tapped stays put and opens downward, instead of following
    /// pushing it up the screen.
    @State private var keepsTop = false
    @State private var keepsTopReset: Task<Void, Never>?
    /// A search result landed here: its row flashes once (`surface` → `canvas`).
    @State private var flashKey: String?
    @State private var flashOn = false
    /// Jump to Source just landed: the outline's halo settles over 0.6 s (`docs/inspector.md` §2.11).
    @State private var sourceSettling = false
    /// VoiceOver moves to the reply Jump to Source landed on.
    @AccessibilityFocusState private var sourceFocused: Bool
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// The first row shown. The chat opens on the latest `pageSize` rows; new rows only add below,
    /// and scrolling near the top shows a page more. (Counting from the end instead, each new row
    /// pushed the oldest out above and shifted everything on screen by its height.)
    @State private var firstShownKey: String?
    /// The last row shown, while reading back far from the end; `nil` shows through the end.
    /// Every row in the window costs every scroll frame (each view's place depends on the
    /// scroll), so reading back keeps a few pages around the screen, never the whole chat: rows
    /// well below go as earlier pages come in above, and come back as the reader returns.
    @State private var lastShownKey: String?
    /// Earlier messages are going in above: the content keeps its bottom in place meanwhile, so
    /// what the reader is looking at stays put.
    @State private var isPrepending = false
    /// The row that was first while a page goes in above it: as it moves down the content, the
    /// view moves with it in the same pass (`ScrollHold`), so what's on screen stays put.
    @State private var heldKey: String?
    @State private var hold = ScrollHold()
    /// Later rows are going back in below (`showLater`).
    @State private var isAppending = false
    /// Blank room at the top where rows that went above the screen were (`dropAbove`): the rows
    /// below stay exactly where they were, so nothing on screen moves, and coming back
    /// (`bringBackAbove`) they take their room again. A scroll can't be moved in the same pass
    /// as content above it changes while it's moving (the size-change anchor holds only at the
    /// very edge, and a scroll position's correction lands a frame late, a flash of other rows).
    @State private var aboveRoom: CGFloat = 0
    /// Rows whose place in the content is read (`edge.frames`), for `dropAbove`.
    @State private var measuredKeys: Set<String> = []
    /// The first row a drop below would take off, whose top is read first (`edge.dropCheckTop`).
    @State private var dropCheckKey: String?
    /// The row VoiceOver goes on to after rows went in under it on the loading row, until its
    /// last element has asked (`landVoiceOver`).
    @State private var voiceOverLanding: VoiceOverLandingCue?
    /// Where VoiceOver is among the transcript's places it's asked onto: the loading row, or the
    /// element of the row it lands on. One state for both, so asking it onto the row is the same
    /// write that takes it off the loading row.
    @AccessibilityFocusState private var voiceOverOn: VoiceOverSpot?
    /// The composer's height over the end of the chat (see the end marker).
    @State private var bottomInset: CGFloat = 0
    /// The jump pill stands in the room between the bars. A composer menu that takes that room
    /// (`docs/composer.md` §1) hides it, rather than pushing it up over the top bar.
    @State private var pillFits = true
    @State private var pillHeight: CGFloat = 52
    /// The New Messages line (`docs/inbox.md` §4): placed when the chat opens with something new,
    /// gone when it closes. Never for messages that arrive while it's open.
    @State private var divider: NewMessagesMarker?
    /// Counted messages below the view not seen yet, in the chat's order: from the line, and
    /// those that arrive while the reader is up in the history (`newMessagesPill`), with the
    /// pill's two steps.
    @State private var below = NewMessagesBelow()
    /// Taps on the pill (a light tap of haptics each).
    @State private var jumps = 0
    // Settings are read when they're used, not through `@AppStorage`: that redrew the whole
    // transcript on every write to the app's settings, a saved draft among them.
    private var openChatsAt: OpenChatsAt {
        OpenChatsAt(rawValue: UserDefaults.standard.string(forKey: PreferenceKey.openChatsAt) ?? "") ?? .firstUnread
    }
    private var keepsAtBottom: Bool {
        UserDefaults.standard.object(forKey: PreferenceKey.keepChatAtBottom) as? Bool ?? SendScroll.keepsAtBottomByDefault
    }
    @Environment(\.scenePhase) private var scenePhase
    /// With VoiceOver on, nearing the top may be VoiceOver's own scroll to the loading row
    /// (`showEarlierAfterVoiceOver`).
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    /// False while the chat is kept hidden behind the shown one (`docs/chat.md` §3c.8) or behind
    /// another place: it stays silent then, with no announcements or ticks of its own.
    @Environment(\.isEnabled) private var isEnabled
    #if os(macOS)
    /// Only the window in front reads: a chat in a window behind another isn't being read.
    @Environment(\.controlActiveState) private var windowState
    /// Which chat window this is, so a flash meant for another window showing the same chat
    /// leaves this one alone.
    @Environment(WindowRouter.self) private var router: WindowRouter?
    private var isReadingWindow: Bool { windowState == .key }
    /// A sidebar or Inspector over the chat keeps Esc for itself.
    @Environment(\.panelOverChat) private var panelOverChat
    #else
    private var isReadingWindow: Bool { true }
    #endif
    /// Only the open chat reads (`docs/inbox.md` §4): backed out of on iPhone, this transcript stays
    /// alive under the list, and what comes in then waits on its row.
    private var isOpen: Bool { BadgeScope.readsAsShown(conversation.inboxKey, open: workspace.unread.openKey) }
    /// Choosing words to quote (`ChooseQuoteSheet`).
    @State private var choosingQuote: QuoteChoice?
    /// A reply open in Select Text.
    @State private var selectingText: SelectTextChoice?
    private static let pageSize = 20
    /// Opening a chat lays out only the latest rows (more than a screen), so the first frame is
    /// cheap while a push or the window animates; the rest of the page follows a moment later,
    /// above, out of sight. At most this many, fewer when they're long (`openingRows`).
    private static let firstFrameRows = 8
    /// The fewest rows a chat opens with, and the room they must cover at the least: two and a
    /// half screens (a screen taken as 900 points until the view has measured its own).
    private static let leastOpeningRows = 3
    private static let openingScreens: CGFloat = 2.5
    private static let assumedScreen: CGFloat = 900
    /// A page of rows (the first, and each earlier one) covers this many screens at the least, or
    /// is `pageSize` rows, whichever is fewer: twenty long replies of code were a dozen screens, all
    /// built in the moments after a chat opened (or in one frame as an earlier page came in).
    private static let pageScreens: CGFloat = 6

    init(conversation: ConversationModel, workspace: BotWorkspace, onTap: (() -> Void)? = nil) {
        self.conversation = conversation
        self.workspace = workspace
        self.onTap = onTap
        _settled = State(initialValue: conversation.pendingUser != nil || conversation.isWorking)
    }

    /// Time for the rest of the first page (`fillWindow`), once the opening animation is done.
    @State private var pageDue = false
    /// Calls whose card is open (Transcript).
    @State private var openCalls: Set<UUID> = []
    /// Calls whose turns show in the chat around their open card: a step tapped in the card's
    /// transcript, so the turn it opens is there (`docs/voice.md` §4.3d). A call without its lines
    /// on this device always shows its turns when open.
    @State private var revealedCalls: Set<UUID> = []
    /// The room between two rows, and between a call's last row and its card.
    private static let rowSpacing: CGFloat = 30

    var body: some View {
        // The running reply is listed by its outline: its words would redraw the whole list.
        let all = conversation.listRows
        let first = firstShownIndex(in: all)
        let end = windowEnd(in: all, from: first)
        let reachesEnd = end == all.count
        // What the whole chat decides is worked out once per change of its rows (`Facts`), not
        // on every redraw (a scroll, a step starting), `docs/chat.md` §3c.10.
        let version = conversation.rowsVersion
        let separators = conversation.transcriptFacts.separators.value(for: .init(
            version: version, first: first, datesOpening: conversation.openedWithHistory,
            today: Calendar.current.startOfDay(for: .now)
        )) { Self.separators(in: all, from: first, datesOpening: conversation.openedWithHistory) }
        let rows = all[first..<end].map { DisplayRow(key: conversation.displayID(for: $0), item: $0) }
        // Calls that ended fold into their card (`callSummary`, `docs/voice.md` §4.3).
        let calls = TalkCenter.shared.records(for: conversation.sessionID)
        // A call with no message in the chat still has its card, for its words or why it ended.
        let folds = CallFolding.folds(Array(all[first..<end]), after: first > 0 ? all[first - 1] : nil, spans: calls.map {
            .init(id: $0.id, start: $0.startedAt, end: $0.endedAt, standsAlone: $0.turns == 0 && ($0.endReason != nil || $0.hasWords))
        }, reachesStart: first == 0, reachesEnd: reachesEnd)
        let unclaimed = Self.unclaimedTeams(in: all, store: conversation.helpers, facts: &conversation.transcriptFacts, version: version)
        // Replies to a voice message open with the Bot's voice (`docs/voice.md` §2).
        let voiceSetting = VoiceRepliesSetting.shared.setting
        let spokenReplies = conversation.transcriptFacts.spokenReplies.value(for: .init(version: version, setting: voiceSetting)) {
            VoiceReplies.turns(in: all, setting: voiceSetting)
        }
        let latestReply = conversation.transcriptFacts.latestReply.value(for: version) {
            all.last { if case .assistant = $0 { true } else { false } }?.id
        }
        // A reply to a routine's or a script's delivery, or to another Bot, says so (`docs/chat.md` §2a).
        let deliveryReplies = conversation.transcriptFacts.deliveryReplies.value(for: version) { Delivery.answering(in: all) }
        ScrollView {
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                if showsLoadingRow(first: first) {
                    // Earlier messages come in as the reader nears the top, a page at a time. A
                    // still skeleton of their lines, not a spinner (`docs/chat.md` §4a).
                    SkeletonRows(count: 1, twoLines: false)
                        .frame(height: Self.loadingRowHeight)
                        // VoiceOver reading back reached it: the earlier page comes in, as for
                        // a reader scrolling up to it (`docs/chat.md` §1).
                        .accessibilityFocused($voiceOverOn, equals: .loading)
                } else if let date = conversation.startedFreshAt {
                    // The chat before this one was archived from here (`startFreshDivider`,
                    // `docs/bots-groups-skills.md` §1.5).
                    StartedFreshDivider(date: date)
                }
                // A call made before the first message here.
                callCards(folds.cardsFirst, calls: calls)
                ForEach(rows, id: \.key) { shown in
                    RowEdges(spacing: Self.rowSpacing) {
                        callFolded(shown.item, folds: folds, calls: calls) {
                            rowView(shown.item, date: separators[shown.item.id], extraTeams: shown.item.id == unclaimed.turnID ? unclaimed.teams : [],
                                    spokenReplies: spokenReplies, latestReply: latestReply, answers: deliveryReplies[shown.item.id])
                        }
                    }
                        // Only the row VoiceOver lands on gets the cue; every other row's stays nil.
                        .environment(\.voiceOverLanding, voiceOverLanding?.key == shown.key ? voiceOverLanding : nil)
                        .background {
                            if flashKey == shown.key {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(Theme.surface)
                                    .opacity(flashOn ? 1 : 0)
                                    .padding(-10)
                            }
                            if shown.key == heldKey {
                                Color.clear
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { old, new in
                                        hold.shift(by: new - old)
                                    }
                            }
                            if shown.key == dropCheckKey {
                                Color.clear
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { top in
                                        edge.dropCheckTop = top
                                    }
                            }
                            if measuredKeys.contains(shown.key) {
                                Color.clear
                                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { frame in
                                        edge.frames[shown.key] = frame
                                    }
                            }
                            #if DEBUG
                            // With the scroll log: each row's top in the content, as it moves, so
                            // a check can tell what moved on screen (`SCROLLRUN set … from`).
                            if Self.logsScroll {
                                Color.clear
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { top in
                                        print(String(format: "SCROLLLOG row %@ %.1f", shown.key, Double(top)))
                                    }
                            }
                            #endif
                            if shown.key == anchorKey {
                                Color.clear
                                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { top in
                                        edge.anchorTop = top
                                        updateRunway()
                                    }
                                    // The message went (a failed send): no room is kept for it.
                                    // (Not when the next message took over.)
                                    .onDisappear {
                                        guard anchorKey == shown.key else { return }
                                        edge.anchorTop = nil
                                        #if DEBUG
                                        if SendFrameTiming.enabled, case .anchor = edge.sendTarget {
                                            edge.clearSendLanding()
                                        }
                                        #endif
                                        updateRunway()
                                    }
                            }
                        }
                        // Rows the window brings back in (pages, rows that went) aren't new: at
                        // full height at once. Grown in, they took a pass at no height first, and
                        // on the Mac that pass was drawn, the chat moving by their height.
                        .transition(isPrepending || isAppending ? .identity : Self.insertion(for: shown.item, holding: holdsTurn))
                }
                if reachesEnd {
                    ForEach(conversation.asides) { aside in
                        AsideCard(aside: aside) { conversation.dismissAside(aside) }
                            .transition(.growIn.combined(with: .opacity).animation(Theme.spring))
                    }
                    // Mid-turn messages not settled into the transcript yet: a steer carried to the
                    // next turn, a missed one, a background run.
                    ForEach(settlingFollowUps) { record in
                        FollowUpRecordRow(record: record, conversation: conversation)
                            .transition(.asymmetric(insertion: .growIn.combined(with: .opacity), removal: .opacity)
                                .animation(.smooth(duration: 0.32)))
                    }
                    // While a turn runs the card is about an earlier one, and its Try Again can't act yet.
                    // A turn the app lost track of says so in its own header, with Reload.
                    if let failure = conversation.turnError, !conversation.isWorking, LostTurn(line: failure.message) == nil {
                        ChatFailureRow(failure: failure, conversation: conversation)
                        .transition(.growIn.combined(with: .opacity).animation(.smooth(duration: 0.3)))
                    }
                } else {
                    // Later messages come back in as the reader nears the bottom (`showLater`).
                    SkeletonRows(count: 1, twoLines: false)
                }
                // The end of the chat, to scroll to (scrolling to an edge doesn't animate). It
                // reaches the composer's height below the end and takes no room, so aligned with
                // the bottom of the view the end sits on the composer, not under it. While the
                // newest turn is shorter than the screen it sits `runway` lower: the room that
                // lets the turn's message stay at the top.
                TranscriptEnd(room: runwayRoom, bottomInset: bottomInset) { top in
                    edge.tailEnd = top - runway
                    // The room after a sent message is in: the glide can reach it.
                    if edge.landing, edge.landingArmed { land() }
                    updateRunway()
                    #if DEBUG
                    if SendFrameTiming.enabled, case .bottom = edge.sendTarget {
                        recordBottomTailMeasured(edge.tailEnd)
                    }
                    #endif
                }
            }
            .scrollTargetLayout()
            .background {
                ScrollHoldFinder(hold: hold)
                // Esc for the source outline rides here: one more modifier on the body type-checks too slowly.
                #if os(macOS)
                SourceReturnEscape(conversation: conversation, panelOverChat: panelOverChat)
                #endif
                deepReturnLander
            }
            .environment(\.motionPauseGate, glidePause)
            // No animation on the whole stack: each card above brings its own, so a reload or a
            // reply streaming in the same moment doesn't move every row with it.
            .frame(maxWidth: Theme.readableWidth)
            .padding(.horizontal, 20)
            .padding(.top, 20 + aboveRoom)
            .padding(.bottom, Self.bottomPadding)
            .frame(maxWidth: .infinity)
            .coordinateSpace(.named(Self.contentSpace))
            .modifier(WholePointHeight())
        }
        .environment(\.references, references)
        .environment(\.widgetHost, conversation.widgetHost)
        .environment(\.helperStore, conversation.isBotChat ? nil : conversation.helpers)
        .environment(\.checkpoints, conversation.usesGateway ? conversation.checkpoints : nil)
        // Opened from search: land on the message that matched (`docs/search.md`).
        .task(id: conversation.searchFocus?.id) { await landOnSearchMatch() }
        // Jump to Source from Pins: the reply the pin came from (`docs/inspector.md` §2.11).
        .task(id: conversation.shownInspector?.sourceReturn?.generation) { await landOnSourceReturn() }
        // ⌘F: the shown match.
        .onChange(of: findTarget) { _, id in
            guard let id, let item = conversation.rows.first(where: { $0.id == id }) else { return }
            Task { await land(on: item) }
        }
        // Which replies can be undone: listed when a chat with file edits opens, as an edit
        // lands, and when a turn ends.
        .task(id: checkpointTrigger) {
            guard conversation.usesGateway, conversation.rows.contains(where: Self.editsFiles) else { return }
            await conversation.checkpoints.refresh()
        }
        .environment(\.disclosures, conversation.disclosures)
        .environment(\.disclosureWillToggle, DisclosureAction {
            keepsTop = true
            keepsTopReset?.cancel()
            keepsTopReset = Task {
                try? await Task.sleep(for: .milliseconds(700))
                guard !Task.isCancelled else { return }
                keepsTop = false
            }
        })
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(sizeChangeAnchor, for: .sizeChanges)
        .scrollDismissesKeyboard(.interactively)
        // Buttons and links in the chat still work; the tap also puts the keyboard away.
        .simultaneousGesture(TapGesture().onEnded { onTap?() }, isEnabled: onTap != nil)
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        #if DEBUG
        .onScrollGeometryChange(for: String.self) { g in
            guard UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") else { return "" }
            return "off=\(Int(g.contentOffset.y)) size=\(Int(g.contentSize.height)) cont=\(Int(g.containerSize.height)) vis=\(Int(g.visibleRect.minY))-\(Int(g.visibleRect.maxY)) ins=\(Int(g.contentInsets.top))/\(Int(g.contentInsets.bottom))"
        } action: { _, line in
            if !line.isEmpty { print("SCROLLLOG \(Int(CACurrentMediaTime() * 1000) % 100_000)ms \(line) follow=\(isFollowing) keepsTop=\(keepsTop)") }
        }
        #endif
        .onScrollGeometryChange(for: ScrollEdge.self) { geometry in
            ScrollEdge(
                // How far the end of the chat is below the composer's top edge (the visible rect
                // runs under the composer).
                distance: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY,
                top: geometry.contentOffset.y + geometry.contentInsets.top,
                height: geometry.contentSize.height,
                inset: geometry.contentInsets.bottom,
                container: geometry.containerSize.height,
                visibleTop: geometry.visibleRect.minY + geometry.contentInsets.top
            )
        } action: { old, new in
            // How far the chat's last content is below the composer: the runway after it is
            // blank, and nothing to come back to.
            let distance = new.distance - runway
            edge.distance = distance
            edge.top = new.top
            edge.visibleTop = new.visibleTop
            edge.container = new.container
            if new.inset != bottomInset { bottomInset = new.inset }
            let fits = new.container >= pillHeight + Self.pillGap
            if fits != pillFits { pillFits = fits }
            // The room between the bars a turn has to fill (the container is what the insets
            // leave): as it is now, keyboard and all, so the chat never scrolls past its message
            // at the top into blank. Also without the keyboard (the smallest inset seen is the
            // composer alone; none at all is the first frame, before the bars): the runway takes
            // that room the moment the keyboard starts to go (`keyboardWillHide`), before the
            // view grows, or the scroll view would pull the message down to fill it.
            if new.inset > 0 { edge.minInset = min(edge.minInset, new.inset) }
            let viewport = new.container + new.inset - min(edge.minInset, new.inset) - Self.landingGap
            let room = new.container - Self.landingGap
            if abs(viewport - edge.viewport) > 0.5 || abs(room - edge.room) > 0.5 {
                edge.viewport = viewport
                edge.room = room
                updateRunway()
            }
            #if DEBUG
            if SendFrameTiming.enabled, edge.sendTarget != .none {
                recordSendScrollGeometry(contentHeight: new.height, distance: distance)
                confirmSendSettledIfReached()
            }
            #endif
            // The message held at the top was pulled down anyway (the view grew with nothing to
            // warn of it: the composer losing a line, the keyboard dragged away): back up it goes.
            if edge.pinned, holdsTurn, runway > 0, !isScrolledByHand, !edge.landing, let anchor = edge.anchorTop,
               new.top < anchor - Self.landingGap - 1 {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { position.scrollTo(y: anchor - Self.landingGap) }
            }
            // Near the top while reading back (or a short page that doesn't fill the screen):
            // the next page of earlier messages, from memory or from the gateway.
            let fillsScreen = new.height > new.container
            // Near the top of the rows shown (below any room left by rows gone above).
            let nearTop = new.visibleTop < 20 + aboveRoom + Self.nearEdge
            let wasNearTop = old.visibleTop < 20 + aboveRoom + Self.nearEdge
            if nearTop, !wasNearTop || isScrolledByHand || !fillsScreen, !isFollowing || isScrolledByHand || !fillsScreen {
                if voiceOver, fillsScreen { showEarlierAfterVoiceOver() } else { showEarlier() }
            }
            // Back down near the last row shown, far back in the chat: later rows come back in.
            if lastShownKey != nil, distance < Self.nearEdge {
                showLater()
            }
            if isScrolledByHand {
                let atEnd = distance <= 72 && lastShownKey == nil
                if isFollowing != atEnd { isFollowing = atEnd }
                return
            }
            // Sending: the glide to the message is on its way or running.
            if edge.landing || edge.gliding { return }
            // Reading the newest turn from its start: nothing moves the view. Past the bottom,
            // the arrow shows there's more.
            if holdsTurn {
                if isFollowing != (distance <= 72) { isFollowing = distance <= 72 }
                return
            }
            // Following: the content grew (text, a row opening, a reply settling) or the composer
            // or window changed. Ease to the new end; a big change goes at once.
            guard isFollowing, !keepsTop, settled, abs(distance) > 0.5 else { return }
            let changed = new.height != old.height || new.inset != old.inset || new.container != old.container
            guard changed else { return }
            #if os(macOS)
            // The Mac keeps to the very end, at once: the bottom anchor (`sizeChangeAnchor`) then
            // carries growing content in the same layout pass. Easing after it instead moved the
            // chat in steps, pauses and jumps (the Mac's scroll view doesn't blend a new scroll
            // animation into one under way), which read as the whole window jittering. Inside the
            // transaction that opened a row the request would take that animation, so: none.
            var now = Transaction()
            now.disablesAnimations = true
            withTransaction(now) { scrollToLatest() }
            #else
            if abs(distance) < 600 {
                // A streaming reply grows many times a second: follow it at most 15 times a
                // second, the last change caught up by a follow at the end of the interval
                // (`docs/chat.md` §3c.10). A big change still goes at once.
                followSoon()
            } else {
                edge.lastFollow = .now
                scrollToLatest()
            }
            #endif
            settleSoon()
        }
        .onScrollPhaseChange { _, phase in scrollPhaseChanged(to: phase) }
        #if DEBUG
        // A scroll run (`-HERMES_SCROLL_RUN`) moves the chat as a finger would.
        .onReceive(NotificationCenter.default.publisher(for: ScrollRun.drags)) { note in
            scrollPhaseChanged(to: note.object as? Bool == true ? .interacting : .idle)
        }
        .onReceive(NotificationCenter.default.publisher(for: ScrollRun.jumpToEnd)) { _ in jumpToEnd() }
        #endif
        #if os(iOS)
        // The keyboard going: the runway takes its room before the view grows (`updateRunway`).
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            edge.keyboardHiding = true
            updateRunway()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
            edge.keyboardHiding = false
            updateRunway()
        }
        #endif
        .onChange(of: all.count, initial: true) {
            pinWindow()
            edge.trim?.cancel()
            edge.trim = Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                trimWindow()
            }
        }
        // Sending turns the page: the message glides up to the top (unless the chat is kept at
        // the bottom, `beginLanding`).
        .onChange(of: conversation.sentTurns) {
            #if DEBUG
            if SendFrameTiming.enabled { recordSendAccepted() }
            #endif
            beginLanding()
        }
        // Only coming onto the loading row or leaving it counts; a swipe between other elements
        // leaves the state nil and redraws nothing.
        .onChange(of: voiceOverOn) { old, new in
            if (old == .loading) != (new == .loading) { voiceOverOnLoading(new == .loading) }
        }
        .overlay(alignment: .bottom) {
            if !isFollowing && settled && pillFits {
                ActivityJumpPill(pill: pill, conversation: conversation, workspace: workspace, face: botFace, action: jump)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        // A taller pill (larger text) may no longer fit the room it was shown in.
                        pillHeight = height
                        let fits = edge.container >= height + Self.pillGap
                        if fits != pillFits { pillFits = fits }
                    }
                    .padding(.bottom, Self.pillGap)
                    // Into the composer's half beside the iPhone Duo's fold (`docs/chat.md` §5).
                    .clearOfFold()
                    .transition(reduceMotion ? .opacity : .offset(y: 12).combined(with: .scale(scale: 0.9)).combined(with: .opacity))
            }
        }
        #if os(iOS)
        // `pinStrip`: the chat's pins over the composer on iPhone, where Pins is a sheet. Outside
        // the jump pill's overlay, so the pill rides above the strip.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if sizeClass == .compact, let host = conversation.widgetHost {
                PinStrip(host: host) { conversation.inspector.openPins() }
            }
        }
        #endif
        #if os(macOS)
        .overlay { SelectionReplyOverlay(words: conversation.selectedWords) }
        .onChange(of: conversation.isWorking, initial: true) { _, working in conversation.selectedWords.streaming = working }
        #endif
        .modifier(InboxBehaviour(view: self, rowCount: all.count,
                                 rowsChange: RowsChange(count: all.count, lastRowID: all.last?.id, completedTurns: conversation.completedTurns,
                                                        isWorking: conversation.isWorking, runsElsewhere: conversation.runsElsewhere)))

        .animation(Theme.snappy, value: isFollowing)
        .onAppear {
            // The chat's first message (the transcript appears with it): it goes to the top too.
            if conversation.pendingUser != nil, conversation.isWorking {
                #if DEBUG
                if SendFrameTiming.enabled { recordSendAccepted() }
                #endif
                beginLanding()
            }
        }
        .task {
            LoadTrace.mark(conversation.stableKey, "transcript appeared (\(conversation.rows.count) rows)")
            // Something new since it was read: open at the New Messages line (`docs/inbox.md` §4).
            // Nothing new: back where it was left, if it was left scrolled up.
            // Back from the turn's Board card: at that turn, whatever is new (`docs/checkpoints.md` §2.1).
            let returned = await landOnDeepReturn(opening: true)
            let opening: UnreadStore.Opening? = if returned { nil } else if let key = conversation.inboxKey { await workspace.unread.opening(for: key) } else { nil }
            LoadTrace.mark(conversation.stableKey, "opening: \(opening == nil ? "nothing new" : "since \(opening?.since?.timeIntervalSince1970 ?? 0), seen \(opening?.seenThrough ?? "-")")")
            if returned {
                // At the turn; shown below.
            } else if let opening, await openAtNew(opening) {
                // Placed; shown below.
            } else if opening == nil, await openWhereLeft() {
                // Back where it was left.
            } else {
                // The rows on screen are measured exactly, so the first offset is the end already;
                // one frame later, make sure (out of sight), then show. Long only if it isn't there.
                for delay in [16, 60, 60] {
                    try? await Task.sleep(for: .milliseconds(delay))
                    if edge.distance <= 16 { break } // (negative: everything fits on screen)
                    scrollToLatest()
                }
            }
            if !settled {
                LoadTrace.mark(conversation.stableKey, "transcript settled, showing")
                #if DEBUG && os(iOS)
                FrameMonitor.shared.mark("chat showing")
                #endif
                withAnimation(.easeOut(duration: 0.15)) { settled = true }
            }
            // After the opening animation (the push), the rest of the page. A chat opened from a
            // search result goes on at once: its landing waits for this page.
            if conversation.searchFocus == nil {
                try? await Task.sleep(for: .milliseconds(450))
            }
            pageDue = true
        }
        .onChange(of: pageDue) { _, due in
            if due { fillWindow() }
        }
        .opacity(settled ? 1 : 0)
        .modifier(TakesOfferedSize())
    }

    private func firstShownIndex(in all: [TranscriptItem]) -> Int {
        if let firstShownKey, let index = all.firstIndex(where: { conversation.displayID(for: $0) == firstShownKey }) {
            return index
        }
        return settled ? pageStart(in: all, above: all.count) : max(0, all.count - openingRows(in: all))
    }

    /// How many of the latest rows a chat opens with: enough to cover the screen a couple of times
    /// over, by their height at the least. A chat of long replies (code, tables) built eight of
    /// them in the frame it opened, half a second; two or three cover the screen.
    private func openingRows(in all: [TranscriptItem]) -> Int {
        let room = max(edge.container, Self.assumedScreen) * Self.openingScreens
        var height: CGFloat = 0
        var count = 0
        for item in all.reversed() {
            count += 1
            height += item.leastHeight
            if count >= Self.firstFrameRows || (count >= Self.leastOpeningRows && height >= room) { break }
        }
        return count
    }

    /// Where a page of rows ending just above `end` starts: `pageSize` rows back, or fewer when they
    /// cover `pageScreens` screens already (by their height at the least).
    private func pageStart(in all: [TranscriptItem], above end: Int) -> Int {
        let room = max(edge.container, Self.assumedScreen) * Self.pageScreens
        let floor = max(0, end - Self.pageSize)
        var height: CGFloat = 0
        var index = end
        while index > floor, height < room {
            index -= 1
            height += all[index].leastHeight
        }
        return index
    }

    /// Past the last row shown: the end of the chat unless the reader is far back in it.
    private func windowEnd(in all: [TranscriptItem], from first: Int) -> Int {
        guard let lastShownKey, let index = all.firstIndex(where: { conversation.displayID(for: $0) == lastShownKey }) else {
            return all.count
        }
        return min(all.count, max(first, index + 1))
    }

    /// A chat read at its end keeps its latest page in the window, not every row since it opened:
    /// each streamed word redraws the window, and on the Mac AppKit walks every view in it per
    /// frame (drag regions, the cursor, focus), so a chat kept open all day slowed down turn by
    /// turn. Rows well above the screen go once rows stop coming; scrolling up brings them back a
    /// page at a time.
    ///
    /// Only while the view sits on the very end and follows it: the end is held, so nothing on
    /// screen moves. A sent message held at the top (`holdsTurn`) is held by a point, which
    /// stayed where it was as the rows above went, and the view showed blank room past the end
    /// until it caught up.
    private func trimWindow() {
        guard isFollowing, !holdsTurn, runway == 0, settled, !isScrolledByHand, !edge.landing, !edge.gliding,
              !isPrepending, abs(edge.distance) <= Self.bottomPadding + 4,
              divider == nil, flashKey == nil, conversation.searchFocus == nil, conversation.findText == nil
        else { return }
        let all = conversation.rows
        let first = firstShownIndex(in: all)
        let visible = Set(edge.visibleKeys)
        guard let firstVisible = all.firstIndex(where: { visible.contains(conversation.displayID(for: $0)) }) else { return }
        // A page kept, and never a row on screen or just above it.
        let target = min(all.count - Self.pageSize, firstVisible - 2)
        guard target - first >= Self.trimSlack else { return }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print("SCROLLLOG trim \(first)->\(target) of \(all.count)") }
        #endif
        var instant = Transaction()
        instant.disablesAnimations = true
        isPrepending = true
        withTransaction(instant) {
            firstShownKey = conversation.displayID(for: all[target])
            forgetRoomAbove()
            scrollToLatest()
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            isPrepending = false
        }
    }

    private func scrollPhaseChanged(to phase: ScrollPhase) {
        #if os(macOS)
        // Reply beside selected words steps aside while the chat moves (`docs/inbox.md` §4).
        conversation.selectedWords.scrolling = phase != .idle
        #endif
        switch phase {
        case .tracking, .interacting, .decelerating:
            if !isScrolledByHand { isScrolledByHand = true }
            // Scrolling by hand ends a Jump to Source: the outline goes and nothing pulls back.
            if conversation.shownInspector?.sourceReturn != nil { conversation.shownInspector?.clearSourceReturn() }
            edge.pinned = false // where the person scrolls it, it stays
            #if DEBUG
            if SendFrameTiming.enabled { recordSendUserTakeover() }
            #endif
            if edge.landing || edge.gliding { abandonGlide() }
        case .idle:
            // (The end of the window isn't the end of the chat while reading far back.)
            let atEnd = edge.distance <= 72 && lastShownKey == nil
            if isScrolledByHand, isFollowing != atEnd { isFollowing = atEnd }
            // Scrolled down to the end of a reply longer than the screen: follow it from here.
            if isScrolledByHand, holdsTurn, runway == 0, atEnd { holdsTurn = false }
            if isScrolledByHand { isScrolledByHand = false }
        case .animating:
            break
        @unknown default:
            break
        }
    }

    /// Rows past a page before the window is trimmed, so it isn't trimmed after every turn.
    private static let trimSlack = 10

    /// Rows the window grows by per frame as it fills.
    private static let fillStep = TranscriptWindow.fillStep

    /// Rows kept past the screen on the side the reader is leaving, reading back.
    private static let keptBeyond = TranscriptWindow.keptBeyond

    /// How near an edge of the window rows come in, held back or a page of earlier ones: early
    /// enough to be built before the reader gets there. A page asked for 400 points from the top
    /// was still going in when a fast scroll reached it.
    private static let nearEdge: CGFloat = 1200

    /// The loading row above the rows shown, and the room it takes with the stack's spacing.
    private static let loadingRowHeight: CGFloat = 20
    /// The room above an element VoiceOver lands on that the view moves to show.
    private static let voiceOverRevealGap: CGFloat = 12
    private static let loadingRoom: CGFloat = loadingRowHeight + 30

    /// `fillWindow` has rows to add and hasn't started on them.
    private var isFillDue: Bool {
        let all = conversation.rows
        return !isPrepending && !isScrolledByHand && lastShownKey == nil
            && pageStart(in: all, above: all.count) < firstShownIndex(in: all)
    }

    /// The rest of the first page, above the rows on screen: the end stays where it is. A few
    /// rows a frame: the page's twelve in one frame took up to half a second in chats of long
    /// replies and tables, a freeze just as the chat had opened.
    private func fillWindow() {
        let all = conversation.rows
        let first = firstShownIndex(in: all)
        let target = pageStart(in: all, above: all.count)
        guard target < first, !isPrepending, !isScrolledByHand, lastShownKey == nil else { return }
        // By key, nearest first: rows can come in while the window fills.
        let keys = stride(from: first - 1, through: target, by: -1).map { conversation.displayID(for: all[$0]) }
        var keep = conversation.displayID(for: all[first])
        var instant = Transaction()
        instant.disablesAnimations = true
        isPrepending = true
        Task { @MainActor in
            var added = 0
            while added < keys.count, !isScrolledByHand {
                added = min(keys.count, added + Self.fillStep)
                let key = keys[added - 1]
                withTransaction(instant) { firstShownKey = key }
                await Task.yield()
                withTransaction(instant) {
                    if isFollowing { scrollToLatest() } else { position.scrollTo(id: keep, anchor: .top) }
                }
                keep = key
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            }
            try? await Task.sleep(for: .milliseconds(250))
            isPrepending = false
        }
    }

    /// Scrolls to the first message with the search result's words and flashes it. A message
    /// not loaded yet brings in older pages, at most 5. Waits for the opening animation (on
    /// iPhone the push) and the first page, so the flash is seen.
    private func landOnSearchMatch() async {
        guard let focus = conversation.searchFocus else { return }
        // Checked every 20 ms: every 100 ms added up to a tenth of a second.
        for _ in 0..<300 where conversation.loadState != .loaded || conversation.rows.isEmpty || !settled || !pageDue {
            try? await Task.sleep(for: .milliseconds(20))
            guard !Task.isCancelled else { return }
        }
        // The rest of the first page goes in first: it keeps the row at the top in place as it
        // fills, which would move the match off the middle.
        for _ in 0..<60 where isPrepending || isFillDue {
            try? await Task.sleep(for: .milliseconds(20))
        }
        guard !Task.isCancelled else { return }
        // The result's own message, from earlier pages if it takes them; only then a looser match.
        var target = focus.match(in: conversation.rows)
        var pages = 0
        while target == nil, conversation.hasEarlierMessages, pages < 5, !Task.isCancelled {
            await conversation.loadEarlier()
            pages += 1
            target = focus.match(in: conversation.rows)
        }
        if target == nil { target = focus.target(in: conversation.rows) }
        LoadTrace.mark(conversation.stableKey, "search: \(target.map { "landing on \($0.id)" } ?? "no match") after \(pages) earlier pages, \(conversation.rows.count) rows\(Task.isCancelled ? ", cancelled" : "")")
        guard !Task.isCancelled else { return }
        if let target { await land(on: target) }
        // Last: the focus is this task's id, and clearing it cancels the task (and its flash).
        if conversation.searchFocus?.id == focus.id { conversation.searchFocus = nil }
    }

    /// The row in-chat find is on.
    private var findTarget: String? {
        guard conversation.findText != nil else { return nil }
        let matches = conversation.findMatches
        return matches.indices.contains(conversation.findIndex) ? matches[conversation.findIndex].id : nil
    }

    /// Brings a row into the window, scrolls it to the middle and flashes it once. A passage just
    /// quoted, or a row already on screen, only flashes. Not animated, it jumps there and the
    /// mark comes and goes without fading.
    private func land(on target: TranscriptItem, scrolls: Bool = true, animated: Bool = true) async {
        let all = conversation.rows
        let key = conversation.displayID(for: target)
        if let index = all.firstIndex(where: { $0.id == target.id }) { bringIntoWindow(index, of: all) }
        if scrolls {
            isFollowing = false
            if animated {
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation(.smooth(duration: 0.35)) { position.scrollTo(id: key, anchor: .center) }
            } else {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { position.scrollTo(id: key, anchor: .center) }
            }
        }
        flashKey = key
        flashOn = true
        try? await Task.sleep(for: .milliseconds(400))
        withAnimation(animated ? .easeOut(duration: 0.8) : nil) { flashOn = false }
        try? await Task.sleep(for: .milliseconds(850))
        if flashKey == key { flashKey = nil }
        // Rows that came in on the way and are well off screen go again.
        dropBelow()
        dropAbove()
    }

    /// The outline's state for a row: set only on the reply Jump to Source landed on.
    private func sourceReturn(on item: TranscriptItem) -> InspectorModel.SourceReturn? {
        guard case .assistant = item, let returned = conversation.shownInspector?.sourceReturn,
              returned.target.turnID == item.id else { return nil }
        return returned
    }

    /// Jump to Source: the reply comes into the window and to the middle, its outline's halo
    /// settles, and VoiceOver moves to it. Under Reduce Motion it's there at once, outline still.
    private func landOnSourceReturn() async {
        guard let returned = conversation.shownInspector?.sourceReturn else { return }
        let all = conversation.rows
        guard let index = all.firstIndex(where: { $0.id == returned.target.turnID }) else { return }
        let key = conversation.displayID(for: all[index])
        bringIntoWindow(index, of: all)
        isFollowing = false
        holdsTurn = false
        sourceSettling = !reduceMotion
        edge.sourceFrame = nil
        // The row takes its outline (and a sheet goes) before the view moves to it.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        func move(_ scroll: () -> Void) {
            if reduceMotion {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant, scroll)
            } else {
                withAnimation(.smooth(duration: 0.45), scroll)
            }
        }
        // A reply taller than the chat lands with its top under the bar, so the outline's header
        // and badge show; centred, they'd be above the window.
        if let top = tallSourceTop() {
            move { position.scrollTo(y: top) }
        } else {
            move { position.scrollTo(id: key, anchor: .center) }
        }
        if !reduceMotion { withAnimation(.easeOut(duration: 0.6)) { sourceSettling = false } }
        try? await Task.sleep(for: .milliseconds(reduceMotion ? 50 : 500))
        guard !Task.isCancelled else { return }
        // A reply measured only once the scroll laid it out: its top, if it turned out too tall.
        if let top = tallSourceTop() { move { position.scrollTo(y: top) } }
        sourceFocused = true
    }

    /// Where to put a reply Jump to Source landed on that doesn't fit the chat, or nil when it
    /// fits (or hasn't been laid out yet).
    private func tallSourceTop() -> CGFloat? {
        guard let frame = edge.sourceFrame, edge.container > 0,
              frame.height > edge.container - Self.landingGap * 2 else { return nil }
        let top = max(0, frame.minY - Self.landingGap)
        // Already there (the second check after a first scroll that landed it).
        if abs(edge.top - top) < 2 { return nil }
        return top
    }

    /// Fixes the window's top once there are rows, so later rows only add below it.
    private func pinWindow() {
        let all = conversation.rows
        guard !all.isEmpty else { return }
        let key = conversation.displayID(for: all[firstShownIndex(in: all)])
        if key != firstShownKey { firstShownKey = key }
    }

    /// The next page of earlier messages, keeping the row that was first on screen where it is.
    /// Rows that went above while reading back come back first, exactly where they were
    /// (`bringBackAbove`). Then rows well below the screen go (`dropBelow`).
    private func showEarlier() {
        guard !isPrepending, !isAppending else { return }
        if !edge.droppedAbove.isEmpty { return bringBackAbove() }
        let all = conversation.rows
        let first = firstShownIndex(in: all)
        guard first > 0 else {
            #if DEBUG
            if Self.logsScroll, !conversation.hasEarlierMessages { print("SCROLLLOG \(Int(CACurrentMediaTime() * 1000) % 100_000)ms at the first message") }
            #endif
            // Everything held is on screen: ask the gateway for the page before it.
            guard conversation.hasEarlierMessages, !conversation.isLoadingEarlier else { return }
            Task {
                await conversation.loadEarlier()
                // Nothing came before after all: the loading row goes, and VoiceOver on it with it.
                landVoiceOver()
                showEarlier()
            }
            return
        }
        // The page before the oldest held message is asked for while rows held above the window
        // still fill the scroll: asked for at the top, a fast scroll waited there for it.
        if TranscriptWindow.fetchesEarlier(first: first, hasEarlier: conversation.hasEarlierMessages, isLoading: conversation.isLoadingEarlier) {
            Task {
                await conversation.loadEarlier()
                // A view that reached the top while the page was on its way waits there without
                // scrolling, so nothing else would show it.
                showEarlierIfNearTop()
            }
        }
        let target = pageStart(in: all, above: first)
        let key = conversation.displayID(for: all[target])
        let answers = ConversationModel.answers(in: all[target..<first])
        var instant = Transaction()
        instant.disablesAnimations = true
        isPrepending = true
        // Its place is read from now, before the page goes in.
        heldKey = conversation.displayID(for: all[first])
        Task { @MainActor in
            // Their Markdown parsed off the main thread first: a page of replies parsed in the
            // frame they go in stuttered the scroll.
            await MarkdownCache.prewarm(answers)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print("SCROLLLOG earlier page \(first)->\(target)") }
            #endif
            // The row that was first holds the view in place as the page goes in above it.
            withTransaction(instant) { firstShownKey = key }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(250))
                heldKey = nil
                isPrepending = false
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
                // Once the view holds still over the page, whose rows are drawn by now.
                landVoiceOver()
                dropBelow()
                showEarlierIfNearTop()
            }
        }
    }

    /// Rows that went above the screen come back, a few a frame, each into the room it left
    /// (`aboveRoom`): the content keeps its length and nothing on screen moves.
    private func bringBackAbove() {
        var instant = Transaction()
        instant.disablesAnimations = true
        isPrepending = true
        Task { @MainActor in
            for _ in 0..<TranscriptWindow.bringBackSteps {
                guard let rows = edge.droppedAbove.last else { break }
                let all = conversation.rows
                guard let index = all.firstIndex(where: { conversation.displayID(for: $0) == rows.key }) else {
                    // Gone (a reload): no room is kept for them.
                    edge.droppedAbove = []
                    withTransaction(instant) { aboveRoom = 0 }
                    break
                }
                edge.droppedAbove.removeLast()
                let loadingChange = Self.loadingRoom * (rowRoomChange(first: firstShownIndex(in: all), to: index))
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print(String(format: "SCROLLLOG back above %@ %.0f", rows.key, rows.height)) }
                #endif
                withTransaction(instant) {
                    firstShownKey = rows.key
                    aboveRoom = edge.droppedAbove.isEmpty ? 0 : max(0, aboveRoom - rows.height - loadingChange)
                }
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            }
            landVoiceOver()
            try? await Task.sleep(for: .milliseconds(250))
            isPrepending = false
            dropBelow()
            showEarlierIfNearTop()
        }
    }

    /// Near the top with VoiceOver on, the earlier page waits a moment. VoiceOver moving onto the
    /// loading row scrolls to it, and that scroll reads as a reader's: a page going in at once
    /// takes the row off screen before VoiceOver is on it, and VoiceOver falls back to the
    /// toolbar. Once it's on the row, the row asks for the page itself (`voiceOverOnLoading`);
    /// any other scroll gets its page after the wait.
    private func showEarlierAfterVoiceOver() {
        guard edge.voiceOverWait == nil, !isPrepending, !isAppending else { return }
        edge.voiceOverWait = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            // VoiceOver's scroll up to the row it lands on reads as a reader's too: the next page
            // waits until the row has asked, so it doesn't go in before VoiceOver is there.
            while !Task.isCancelled, voiceOverLanding != nil {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            edge.voiceOverWait = nil
            showEarlier()
        }
    }

    /// VoiceOver came onto the loading row, or left it. Reading back reached it: the earlier rows
    /// come in, as for a reader scrolling up to it, and VoiceOver goes on into them
    /// (`landVoiceOver`). Leaving it while they go in is the loading row moving off under
    /// VoiceOver, not the reader leaving.
    private func voiceOverOnLoading(_ focused: Bool) {
        edge.voiceOverOnLoading = focused
        edge.voiceOverLoadingWent = false
        guard focused else {
            // The row went from under VoiceOver because the first message is in, not because the
            // reader moved on: the landing still goes ahead (`landVoiceOver`).
            if edge.voiceOverBelow != nil, !showsLoadingRow(first: firstShownIndex(in: conversation.rows)) {
                edge.voiceOverLoadingWent = true
                return
            }
            if !isPrepending, !conversation.isLoadingEarlier { edge.voiceOverBelow = nil }
            return
        }
        // The row asks for the page itself, rather than the scroll that brought VoiceOver to it.
        // That scroll reads as a reader's (`isScrolledByHand`) until it settles, but only
        // VoiceOver moves its focus onto the row.
        edge.voiceOverWait?.cancel()
        edge.voiceOverWait = nil
        let all = conversation.rows
        guard !all.isEmpty else { return }
        // Rows already going in go in above the row held in place.
        edge.voiceOverBelow = heldKey ?? conversation.displayID(for: all[firstShownIndex(in: all)])
        landVoiceOver()
        guard edge.voiceOverBelow != nil else { return }
        // VoiceOver passes over a move asked for while it's still settling on the row (its scroll
        // there, its speech), so the page goes in once it has.
        edge.voiceOverWait = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, edge.voiceOverBelow != nil else { return }
            edge.voiceOverWait = nil
            showEarlier()
        }
    }

    /// Rows went in above the row VoiceOver's loading row was on: VoiceOver goes on to the last of
    /// them, the row just above that one, so reading back carries on into them rather than off to
    /// the toolbar (`docs/chat.md` §1). When the loading row goes instead (the first message is
    /// in), to the first message. Once they're drawn.
    private func landVoiceOver() {
        guard let below = edge.voiceOverBelow else { return }
        let all = conversation.rows
        // A scroll while VoiceOver is still on the loading row is VoiceOver's, not the reader's.
        guard !isScrolledByHand || voiceOverStillOnLoading, let index = all.firstIndex(where: { conversation.displayID(for: $0) == below }) else {
            edge.voiceOverBelow = nil
            edge.voiceOverLoadingWent = false
            return
        }
        let first = firstShownIndex(in: all)
        guard first < index || !showsLoadingRow(first: first) else { return }
        edge.voiceOverBelow = nil
        let target = conversation.displayID(for: all[first < index ? index - 1 : index])
        // The row's last element asks, once it's drawn (`VoiceOverLandingTarget`); every row has
        // one. The two seconds are a backstop for a row drawn with nothing in it.
        let cue = VoiceOverLandingCue(key: target, focus: $voiceOverOn, stillOnLoading: { voiceOverStillOnLoading }, landed: voiceOverLanded,
                                      reveal: revealVoiceOverLanding)
        voiceOverLanding = cue
        edge.voiceOverLandingWait?.cancel()
        edge.voiceOverLandingWait = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, voiceOverLanding === cue else { return }
            voiceOverLanding = nil
            edge.voiceOverLoadingWent = false
        }
    }

    /// VoiceOver is on the loading row, or was when the row went as the first message came in.
    private var voiceOverStillOnLoading: Bool {
        edge.voiceOverOnLoading || edge.voiceOverLoadingWent
    }

    /// The element VoiceOver lands on starts above the screen (a widget's title under the top bar,
    /// its card's last rows showing): the view moves down just enough to show it, as VoiceOver
    /// takes no move to an element off screen. It moves by the hidden part and the gap, at once.
    /// Nothing moves when the element starts on screen, however close to the top bar.
    private func revealVoiceOverLanding(top: CGFloat) {
        let hidden = edge.visibleTop - top
        guard hidden > 0 else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { position.scrollTo(y: max(0, edge.top - hidden - Self.voiceOverRevealGap)) }
    }

    /// The row's last element asked VoiceOver onto itself, or gave up (VoiceOver moved on).
    private func voiceOverLanded(_ cue: VoiceOverLandingCue) {
        guard voiceOverLanding === cue else { return }
        edge.voiceOverLandingWait?.cancel()
        edge.voiceOverLandingWait = nil
        voiceOverLanding = nil
        edge.voiceOverLoadingWent = false
    }

    /// Once a page is in: the next one, if the view still sits near the top. A scroll asks for it
    /// otherwise, and a view waiting at the top doesn't scroll, so it would wait there for good.
    private func showEarlierIfNearTop() {
        guard edge.visibleTop < 20 + aboveRoom + Self.nearEdge, !isFollowing || isScrolledByHand || edge.voiceOverBelow != nil,
              voiceOverLanding == nil else { return }
        showEarlier()
    }

    /// The loading row above the rows shown: more is held above them, or the gateway has more.
    private func showsLoadingRow(first: Int) -> Bool {
        first > 0 || conversation.hasEarlierMessages
    }

    /// 1 when the loading row appears as the first row shown goes from `first` to `next`, -1 when
    /// it goes, 0 otherwise.
    private func rowRoomChange(first: Int, to next: Int) -> CGFloat {
        let before = showsLoadingRow(first: first), after = showsLoadingRow(first: next)
        return before == after ? 0 : after ? 1 : -1
    }

    /// Back down near the last row shown while reading back: the rows after it go back in, a few
    /// a frame, below the screen (the top anchor: nothing on screen moves). Then rows well above
    /// the screen go (`dropAbove`).
    private func showLater() {
        guard let lastShownKey, !isAppending, !isPrepending else { return }
        let all = conversation.rows
        guard let last = all.firstIndex(where: { conversation.displayID(for: $0) == lastShownKey }) else {
            // The row went (a reload): through the end, as before.
            self.lastShownKey = nil
            return
        }
        guard let target = TranscriptWindow.lastAfterShowLater(last: last, count: all.count) else {
            self.lastShownKey = nil
            return
        }
        let keys = (last + 1...target).map { conversation.displayID(for: all[$0]) }
        let reachesEnd = target == all.count - 1
        let answers = ConversationModel.answers(in: all[(last + 1)...target])
        var instant = Transaction()
        instant.disablesAnimations = true
        isAppending = true
        Task { @MainActor in
            await MarkdownCache.prewarm(answers)
            var added = 0
            while added < keys.count {
                added = min(keys.count, added + Self.fillStep)
                let key: String? = added == keys.count && reachesEnd ? nil : keys[added - 1]
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print("SCROLLLOG later in \(added)/\(keys.count)") }
                #endif
                withTransaction(instant) { self.lastShownKey = key }
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            }
            isAppending = false
            // Still at the last row shown (a quick scroll, or one resting there): the next rows.
            if !dropAbove(), self.lastShownKey != nil, edge.distance < Self.nearEdge { showLater() }
        }
    }

    /// Reading back: rows more than `keptBeyond` below the screen leave the window. Only rows
    /// below change, so with the top anchor the view keeps its place. The first row to go is
    /// measured first: the rows counted as on screen (`visibleKeys`) can still be the ones a
    /// page going in above pushed off it, and a drop counted from them took the rows on screen.
    private func dropBelow() {
        guard !isFollowing, !isPrepending, !isAppending, !edge.landing, !edge.gliding, flashKey == nil, dropCheckKey == nil else { return }
        let all = conversation.rows
        let visible = Set(edge.visibleKeys)
        guard let lastVisible = all.lastIndex(where: { visible.contains(conversation.displayID(for: $0)) }) else { return }
        let end = windowEnd(in: all, from: firstShownIndex(in: all))
        guard let target = TranscriptWindow.lastAfterDropBelow(lastVisible: lastVisible, end: end) else { return }
        let last = conversation.displayID(for: all[target])
        let going = conversation.displayID(for: all[target + 1])
        Task { @MainActor in
            defer { dropCheckKey = nil }
            edge.dropCheckTop = nil
            dropCheckKey = going
            for _ in 0..<6 where edge.dropCheckTop == nil {
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            }
            // Not measured, the reader went on, or the row is on screen: another time.
            let screenBottom = edge.visibleTop + edge.container
            guard let top = edge.dropCheckTop, !isFollowing, !isPrepending, !isAppending, !edge.landing, !edge.gliding,
                  TranscriptWindow.dropsOnlyBelow(firstGoingTop: Double(top), screenBottom: Double(screenBottom)),
                  conversation.rows.contains(where: { conversation.displayID(for: $0) == last }) else {
                #if DEBUG
                if Self.logsScroll { print("SCROLLLOG no drop below: row at \(Int(edge.dropCheckTop ?? -1)), screen ends \(Int(screenBottom))") }
                #endif
                return
            }
            #if DEBUG
            if Self.logsScroll { print("SCROLLLOG drop below \(end - 1)->\(target) of \(all.count)") }
            #endif
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { lastShownKey = last }
        }
    }

    /// Reading back down: rows more than `keptBeyond` above the screen leave the window, and the
    /// room they took stays (`aboveRoom`), so the content keeps its length and nothing on screen
    /// moves. They're measured first, a few rows at a time, to come back the same way.
    @discardableResult
    private func dropAbove() -> Bool {
        guard !isFollowing, !isPrepending, !isAppending, !edge.landing, !edge.gliding, flashKey == nil else {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print("SCROLLLOG no drop above: following \(isFollowing) prepending \(isPrepending) appending \(isAppending)") }
            #endif
            return false
        }
        let all = conversation.rows
        let visible = Set(edge.visibleKeys)
        guard let firstVisible = all.firstIndex(where: { visible.contains(conversation.displayID(for: $0)) }) else { return false }
        let first = firstShownIndex(in: all)
        guard let target = TranscriptWindow.firstAfterDropAbove(firstVisible: firstVisible, first: first) else {
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print("SCROLLLOG no drop above: first \(first), first on screen \(firstVisible)") }
            #endif
            return false
        }
        // The first row of each few, and the row that becomes first.
        var marks = Array(stride(from: first, to: target, by: Self.fillStep))
        marks.append(target)
        let keys = marks.map { conversation.displayID(for: all[$0]) }
        var instant = Transaction()
        instant.disablesAnimations = true
        isPrepending = true
        Task { @MainActor in
            defer {
                measuredKeys = []
                edge.frames = [:]
            }
            edge.frames = [:]
            measuredKeys = Set(keys)
            for _ in 0..<6 where keys.contains(where: { edge.frames[$0] == nil }) {
                await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            }
            let frames = keys.compactMap { edge.frames[$0] }
            // Not measured (rows changed meanwhile), or the reader went on: another time.
            guard frames.count == keys.count, !isFollowing, !edge.landing, !edge.gliding,
                  let firstNow = conversation.rows.firstIndex(where: { conversation.displayID(for: $0) == keys[0] }),
                  firstNow == firstShownIndex(in: conversation.rows) else {
                isPrepending = false
                return
            }
            let dropped = zip(keys, zip(frames, frames.dropFirst())).map { key, pair in (key: key, height: pair.1.minY - pair.0.minY) }
            let removed = frames[frames.count - 1].minY - frames[0].minY
            let loadingChange = Self.loadingRoom * rowRoomChange(first: first, to: target)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") { print(String(format: "SCROLLLOG drop above %d->%d of %d, room +%.0f", first, target, all.count, removed - loadingChange)) }
            #endif
            withTransaction(instant) {
                firstShownKey = keys[keys.count - 1]
                aboveRoom += removed - loadingChange
            }
            edge.droppedAbove.append(contentsOf: dropped)
            await withCheckedContinuation { done in NextFrame.run { done.resume() } }
            try? await Task.sleep(for: .milliseconds(250))
            isPrepending = false
            if lastShownKey != nil, edge.distance < Self.nearEdge { showLater() }
        }
        return true
    }

    /// A row the app is about to scroll to goes into the window: rows between it and the window
    /// come in with it, and once the reader moves on, the ones well off screen go again.
    private func bringIntoWindow(_ index: Int, of all: [TranscriptItem]) {
        var instant = Transaction()
        instant.disablesAnimations = true
        if index < firstShownIndex(in: all) {
            withTransaction(instant) {
                firstShownKey = conversation.displayID(for: all[index])
                forgetRoomAbove()
            }
        }
        if lastShownKey != nil, index >= windowEnd(in: all, from: firstShownIndex(in: all)) {
            let last = index + Self.keptBeyond
            withTransaction(instant) { lastShownKey = last < all.count - 1 ? conversation.displayID(for: all[last]) : nil }
        }
    }

    /// Far back in the chat, to the end: the window becomes the end's page at once and the view
    /// goes to it (there's no gliding through rows that aren't there).
    private func showEndPage() {
        let all = conversation.rows
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            lastShownKey = nil
            if !all.isEmpty { firstShownKey = conversation.displayID(for: all[max(0, all.count - Self.pageSize)]) }
            forgetRoomAbove()
            scrollToLatest()
        }
    }

    /// The window moved to the end or to a row the app scrolls to: rows that went above don't
    /// come back into their room any more.
    private func forgetRoomAbove() {
        edge.droppedAbove = []
        if aboveRoom != 0 { aboveRoom = 0 }
    }

    private func rowView(_ item: TranscriptItem, date: Date?, extraTeams: [String], spokenReplies: Set<String>, latestReply: String?, answers: Answering? = nil) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            if let date {
                DateSeparator(date: date)
            }
            if let divider, divider.rowID == item.id {
                NewMessagesDivider(count: divider.count)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.contentSpace)).minY } action: { top in
                        edge.dividerTop = top
                    }
                    .transition(.opacity.animation(.easeOut(duration: 0.3)))
            }
            if let answers {
                VStack(alignment: .leading, spacing: 8) {
                    DeliveryReplyCaption(answering: answers, botName: { conversation.botTitle($0) })
                    row(for: item, extraTeams: extraTeams, spokenReplies: spokenReplies, latestReply: latestReply)
                        .modifier(SourceReturnFrame(returned: sourceReturn(on: item), settling: sourceSettling, focus: $sourceFocused))
                        .modifier(DeepReturnLandedTurn(item: item, conversation: conversation) { edge.turnFrames[item.id] = $0 })
                }
            } else {
                row(for: item, extraTeams: extraTeams, spokenReplies: spokenReplies, latestReply: latestReply)
                    .modifier(SourceReturnFrame(returned: sourceReturn(on: item), settling: sourceSettling, focus: $sourceFocused))
                    .modifier(DeepReturnLandedTurn(item: item, conversation: conversation) { edge.turnFrames[item.id] = $0 })
            }
        }
        .background {
            if sourceReturn(on: item) != nil {
                Color.clear
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.contentSpace)) } action: { frame in
                        edge.sourceFrame = frame
                    }
            }
        }
    }

    /// Helper teams no `delegate_task` in the chat claims (seen before the call returned, or a chat
    /// opened mid-run), for the latest reply. Reads only the store's team list, which changes when
    /// a team comes or goes, not on every helper event.
    /// The walk over the rows is kept in `facts` until they change; the store is asked every time,
    /// so the transcript keeps observing its team list.
    static func unclaimedTeams(in rows: [TranscriptItem], store: HelperStore, facts: inout Facts, version: Int) -> (turnID: String?, teams: [String]) {
        guard !store.teamKeys.isEmpty else { return (nil, []) }
        let claims = facts.claims.value(for: version) { Self.claims(in: rows) }
        return (claims.latest, store.unanchoredTeamIDs(claimed: claims.claimed))
    }

    /// The chat's latest reply, and every helper team its `delegate_task` calls claim.
    static func claims(in rows: [TranscriptItem]) -> Facts.Claims {
        var claims = Facts.Claims()
        for item in rows {
            guard case .assistant(let turn) = item else { continue }
            claims.latest = turn.id
            for step in turn.steps {
                guard case .tool(let tool) = step, tool.name == "delegate_task" else { continue }
                if let call = tool.callID { claims.claimed.insert(call) }
                if let stored = StoredDelegation(tool: tool) { claims.claimed.insert(stored.delegationID) }
            }
        }
        return claims
    }

    /// What a body pass works out from the whole chat, kept by the chat until its rows change
    /// (`ConversationModel.rowsVersion`, `docs/chat.md` §3c.10). Each is worked out from the same
    /// rows as before; only how often changes.
    struct Facts {
        struct SeparatorKey: Equatable {
            var version: Int
            var first: Int
            var datesOpening: Bool
            /// Today's line depends on what today is.
            var today: Date
        }

        struct SpokenKey: Equatable {
            var version: Int
            var setting: VoiceReplies.Setting
        }

        struct Claims {
            var latest: String?
            var claimed: Set<String> = []
        }

        var separators = Memo<SeparatorKey, [String: Date]>()
        var claims = Memo<Int, Claims>()
        var spokenReplies = Memo<SpokenKey, Set<String>>()
        var latestReply = Memo<Int, String?>()
        /// The latest stored reply (not the running one), which Branch treats as the chat's end.
        var latestStoredReply = Memo<Int, String?>()
        var deliveryReplies = Memo<Int, [String: Answering]>()
    }

    /// Where the end of the chat is, and what moves it.
    private struct ScrollEdge: Equatable {
        var distance: CGFloat
        /// Where the view is, as the point `ScrollPosition.scrollTo(y:)` takes (below the top bar).
        var top: CGFloat
        var height: CGFloat
        var inset: CGFloat
        var container: CGFloat
        /// The top of what's visible, under the top bar, in the content's coordinates.
        var visibleTop: CGFloat
    }

    /// Steers still waiting in the running turn show inside it; the rest after the transcript.
    private var settlingFollowUps: [FollowUpRecord] {
        let liveID = conversation.liveTurnID
        return conversation.followUps.filter { !($0.state == .steerWaiting && $0.turnID == liveID && liveID != nil) }
    }

    @Observable final class RunwayRoom {
        var height: CGFloat = 0
    }

    /// The end of the chat (see the end marker in `body`), with the runway below the newest turn.
    private struct TranscriptEnd: View {
        let room: RunwayRoom
        let bottomInset: CGFloat
        /// Where the end is in the content (its top, before the runway).
        let onMove: (CGFloat) -> Void

        var body: some View {
            Color.clear
                .frame(height: bottomInset)
                .id(TranscriptView.endID)
                .onGeometryChange(for: CGFloat.self, of: { $0.frame(in: .named(TranscriptView.contentSpace)).minY }, action: onMove)
                .padding(.top, room.height - 30) // no stack spacing above it
                .padding(.bottom, -bottomInset)
        }
    }

    final class EdgeTracker {
        /// Not measured yet: as far from the end as can be.
        var distance: CGFloat = .greatestFiniteMagnitude
        var flip = false
        var settle: Task<Void, Never>?
        /// When the chat last followed its growing end, and the follow waiting for the interval
        /// after it to pass (iPhone and iPad).
        var lastFollow: ContinuousClock.Instant?
        var pendingFollow: Task<Void, Never>?
        /// Where the newest turn's message starts and the chat's content ends, in the content's
        /// own coordinates.
        var anchorTop: CGFloat?
        var tailEnd: CGFloat?
        /// The smallest bottom inset seen (the composer without the keyboard), and the room
        /// between the bars a turn fills.
        var minInset: CGFloat = .greatestFiniteMagnitude
        var viewport: CGFloat = 0
        /// The room between the bars as it is now (less than `viewport` while the keyboard is up).
        var room: CGFloat = 0
        /// The keyboard is on its way down: the runway takes the room it leaves already.
        var keyboardHiding = false
        /// A sent message glided to the top and sits there, not moved by hand since.
        var pinned = false
        /// The height between the bars.
        var container: CGFloat = 0
        /// Where the view is (`ScrollEdge.top`).
        var top: CGFloat = 0
        /// VoiceOver is on the loading row, which was just above this row when it came there
        /// (`voiceOverOnLoading`).
        var voiceOverBelow: String?
        /// VoiceOver is on the loading row now (`voiceOverOnLoading`).
        var voiceOverOnLoading = false
        /// The loading row went with VoiceOver on it, as the first message came in: VoiceOver
        /// didn't move, so it lands as if still there (`voiceOverOnLoading`).
        var voiceOverLoadingWent = false
        /// The earlier page waiting for VoiceOver to settle (`showEarlierAfterVoiceOver`).
        var voiceOverWait: Task<Void, Never>?
        /// The end of the wait for the row VoiceOver lands on to ask (`landVoiceOver`).
        var voiceOverLandingWait: Task<Void, Never>?
        /// The top of what's visible (`ScrollEdge.visibleTop`).
        var visibleTop: CGFloat = 0
        /// A message was just sent: the glide to it waits for the room after it.
        var landing = false
        /// The send glide is in flight (until `endGlide()` settles it or the person takes over).
        var gliding = false
        /// The runway for the sent message has gone in; the glide goes once it's laid out.
        var landingArmed = false
        var landingFallback: Task<Void, Never>?
        /// Counts glides, so a glide waiting for its frame (or its end) knows it's still the latest.
        var glide = 0
        /// Where the New Messages line is, in the content's coordinates.
        var dividerTop: CGFloat?
        /// Where the reply Jump to Source landed on is, in the content's coordinates.
        var sourceFrame: CGRect?
        /// Where the replies that used tools start, in the content's coordinates, for the way back
        /// from a turn's Board card (`docs/checkpoints.md` §2.1).
        var turnFrames: [String: CGFloat] = [:]
        /// Where the rows in `measuredKeys` are, in the content's coordinates.
        var frames: [String: CGRect] = [:]
        /// Where the row in `dropCheckKey` starts, in the content's coordinates.
        var dropCheckTop: CGFloat?
        /// Rows gone above the screen, nearest last: the first row of each few and the room
        /// they took (rows and spacing), so they come back exactly where they were.
        var droppedAbove: [(key: String, height: CGFloat)] = []
        /// The rows on screen, top to bottom (their display keys).
        var visibleKeys: [String] = []
        /// The window's next trim (`trimWindow`), once rows stop coming.
        var trim: Task<Void, Never>?
        #if DEBUG
        struct BottomFollow: Equatable {
            /// Bottom edge (`maxY` in `contentSpace`) of the current send's live turn row,
            /// populated by `SendLiveProbe` for `edge.timedTurnID`. `nil` until this send's
            /// own rows have laid out.
            var liveRowMaxY: CGFloat?
            /// `tailEnd` reported by `TranscriptEnd` after this send began (`nil` until
            /// `TranscriptEnd` updates after `beginBottomFollowTiming`).
            var tailEnd: CGFloat?
            /// Latest `ScrollEdge` snapshot (`contentSize.height`, `distance`) observed
            /// after this send began; never carries pre-send values from a previous message.
            var scrollContentHeight: CGFloat?
            var scrollDistance: CGFloat?
            var layoutRecorded = false
        }

        enum SendTarget: Equatable {
            case none
            /// Page-turn landing toward `anchorTop - landingGap`; `ready` turns true once the
            /// anchor scroll is requested (Reduce Motion) or the landing glide pins, and
            /// `requestedTop` stores the scroll target passed to `scrollToAnchor()`.
            case anchor(ready: Bool, requestedTop: CGFloat?)
            /// Bottom-follow send (`keepsAtBottom` or no pending user bubble): waits for a
            /// measurement of this send's own rows and a consistent post-send `ScrollEdge`
            /// bottom position before recording `send.layout` and `send.settled`.
            case bottom(BottomFollow)
        }

        /// Shared `SendFrameTiming` generation owned by this transcript's active send (`0` = none).
        /// Kept out of SwiftUI state so recording milestones never redraws the transcript.
        var sendGeneration: UInt64 = 0
        /// Live turn id paired with `sendGeneration` so `firstWork`/`firstProse` fire only for
        /// that turn while `sendGeneration` remains the current global send.
        var timedTurnID: String?
        /// True while automatic landing or post-send follow is active and can be cancelled by
        /// manual drag/scroll (`send.userTakeover`).
        var sendAutoMoving = false
        /// Geometry target required before emitting `send.settled`.
        var sendTarget: SendTarget = .none

        func clearSendLanding() {
            sendAutoMoving = false
            sendTarget = .none
        }

        func recordFirstWork(for turnID: String) {
            guard timedTurnID == turnID else { return }
            SendFrameTiming.recordPhase(.firstWork, generation: sendGeneration)
        }

        func recordFirstProse(for turnID: String) {
            guard timedTurnID == turnID else { return }
            SendFrameTiming.recordPhase(.firstProse, generation: sendGeneration)
        }
        #endif
    }

    /// A row and the identity it's drawn under (`ConversationModel.displayID(for:)`).
    private struct DisplayRow {
        let key: String
        let item: TranscriptItem
    }

    /// The message you send takes its room at once (the chat glides it up to the top) and
    /// settles in with a little scale. Rows coming in while a turn is read from its start fade in
    /// where they belong: below the message, in room that's already there. Elsewhere (following
    /// the end) new rows open up their room as they come in (`GrowIn`), so the chat following them
    /// glides up instead of jumping by the row's height.
    private static func insertion(for item: TranscriptItem, holding: Bool) -> AnyTransition {
        switch item {
        case .user(let entry) where entry.isFromPerson && entry.id.hasPrefix("local-"):
            #if os(macOS)
            // On macOS, a per-row insertion animation runs SwiftUI's ViewGraph animation clock
            // across all transcript rows during the send glide.
            .identity
            #else
            .asymmetric(
                insertion: .scale(scale: 0.96, anchor: .bottomTrailing)
                    .combined(with: .opacity.animation(.easeOut(duration: 0.2))),
                removal: .identity
            )
            #endif
        // The reply starting with your message: it fades in below it.
        case .assistant(let turn) where turn.isWorking:
            .asymmetric(insertion: .opacity, removal: .identity)
        default:
            holding
                ? .asymmetric(insertion: .opacity, removal: .identity)
                : .asymmetric(insertion: .growIn.combined(with: .opacity), removal: .identity)
        }
    }

    /// Time separators (`dateSeparator`): before the first message of each day and after a gap
    /// of more than an hour.
    /// - Parameter datesOpening: the first message of today gets one too (a chat opened with its
    ///   history). A chat started here gets none until a gap, so none appears above it later.
    /// - Parameter first: only rows from here on (the ones shown) get lines, so a streamed token
    ///   doesn't walk the whole history.
    static func separators(in rows: [TranscriptItem], from first: Int = 0, datesOpening: Bool) -> [String: Date] {
        var result: [String: Date] = [:]
        let calendar = Calendar.current
        // The nearest dated row above the window decides the first shown row's line.
        var previous: Date? = rows[..<min(first, rows.count)].reversed().lazy.compactMap(Self.date(of:)).first
        for row in rows[min(first, rows.count)...] {
            guard let date = Self.date(of: row) else { continue }
            if let previous {
                if !calendar.isDate(date, inSameDayAs: previous) || date.timeIntervalSince(previous) > 3600 {
                    result[row.id] = date
                }
            } else if !calendar.isDateInToday(date) || datesOpening {
                result[row.id] = date
            }
            previous = date
        }
        return result
    }

    private static func date(of row: TranscriptItem) -> Date? {
        switch row {
        case .user(let entry): entry.timestamp
        case .assistant(let turn): turn.startedAt
        case .command(let command): command.timestamp
        case .notice: nil
        }
    }

    /// What this chat's text can name: its gateway's Bots, files, and the skills and commands
    /// it knows. Drawn as pills and cards.
    private var references: ReferenceContext {
        conversation.references(in: workspace)
    }

    private static let endID = "transcript-end"
    nonisolated static let contentSpace = "transcript-content"
    #if DEBUG
    private static let logsScroll = UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG")
    #endif
    /// Between the top bar and a message sending put at the top.
    private static let landingGap: CGFloat = 14
    /// The jump pill's gap above the composer (`docs/inbox.md`, the jump pill).
    private static let pillGap: CGFloat = 12
    private static let bottomPadding: CGFloat = 12
    /// The glide of a sent message up to the top: off at once, eased into place, and done at a
    /// set time. (A spring's `.smooth(duration: 0.5)` crept the last few points for a while.)
    private static let landingDuration = 0.42
    private static let landingMotion = Animation.timingCurve(0.32, 0, 0.12, 1, duration: landingDuration)

    /// A message was sent: it becomes the turn the chat holds at the top. The glide waits a frame
    /// or two for the message's place and the room after it to be measured (`updateRunway`).
    /// With Keep chat at bottom when sending on, the chat goes to its end instead and follows the
    /// reply from there (`SendScroll`).
    private func beginLanding() {
        let entry = conversation.pendingUser
        let scroll = SendScroll.onSend(keepsAtBottom: keepsAtBottom, messageShown: entry != nil)
        guard scroll == .turnPage, let entry else {
            return followSentMessage()
        }
        #if DEBUG && os(iOS)
        FrameMonitor.shared.mark("send: landing begins")
        #endif
        // Sent from far back in the chat: the end's page first, and the glide starts from its end.
        let fromFarBack = lastShownKey != nil
        if fromFarBack { showEndPage() }
        // Not part of the send's animation: nothing on screen changes with it.
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            anchorKey = conversation.displayID(for: .user(entry))
            holdsTurn = true
            isFollowing = true
            // Held where it is by a point, not by the end's id. A position held by id keeps that
            // view in place as the content changes: the runway going in below dragged the whole
            // chat up by its height in one frame, before the glide had begun.
            if !fromFarBack { position.scrollTo(y: edge.top) }
        }
        edge.anchorTop = nil
        edge.pinned = false
        edge.landing = true
        edge.gliding = !reduceMotion
        if !reduceMotion, !glidePause.isPaused {
            glidePause.isPaused = true
            FaceTicker.shared.beginPause()
        }
        edge.landingArmed = false
        edge.landingFallback?.cancel()
        edge.landingFallback = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, edge.landing else { return }
            land()
        }
    }

    /// Sending with nothing to turn the page to, or with Keep chat at bottom when sending on: the
    /// chat goes to its end and follows what comes. A turn held at the top before the setting was
    /// turned on lets go, and its blank room goes with it.
    private func followSentMessage() {
        if keepsAtBottom {
            abandonGlide()
            edge.pinned = false
            edge.anchorTop = nil
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) {
                anchorKey = nil
                holdsTurn = false
            }
            updateRunway()
            // Sent from far back in the chat: the end's page, at its end.
            if lastShownKey != nil {
                isFollowing = true
                showEndPage()
                #if DEBUG
                if SendFrameTiming.enabled { beginBottomFollowTiming() }
                #endif
                return
            }
        }
        isFollowing = true
        // Kept at the bottom, the Mac goes to the end at once, as its follow does: an eased
        // scroll there would be under way as the reply's first lines arrive, and the Mac's scroll
        // view doesn't blend one scroll animation into the next.
        #if os(macOS)
        let atOnce = keepsAtBottom
        #else
        let atOnce = followsAtOnce
        #endif
        if atOnce {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { scrollToLatest() }
        } else {
            withAnimation(Self.rowsAnimation) { scrollToLatest() }
        }
        #if DEBUG
        if SendFrameTiming.enabled { beginBottomFollowTiming() }
        #endif
    }

    private func land() {
        cancelLanding()
        guard anchorKey != nil else {
            #if DEBUG
            if SendFrameTiming.enabled { edge.clearSendLanding() }
            #endif
            return endGlide()
        }
        #if DEBUG
        if SendFrameTiming.enabled { recordAnchorLayoutIfMeasured() }
        if UserDefaults.standard.bool(forKey: "HERMES_SCROLL_LOG") {
            // (Formatted, not `Int(_:)`: the smallest inset is infinite until one is seen.)
            let numbers = [edge.anchorTop ?? -1, edge.tailEnd ?? -1, runway, edge.viewport, edge.minInset].map { String(format: "%.0f", Double($0)) }
            print("SCROLLLOG land anchorTop/tailEnd/runway/viewport/minInset=\(numbers.joined(separator: "/"))")
        }
        #endif
        if reduceMotion {
            #if DEBUG
            let requestedTop = SendFrameTiming.enabled ? edge.anchorTop.map { max(0, $0 - Self.landingGap) } : nil
            #endif
            scrollToAnchor()
            edge.pinned = true
            #if DEBUG
            if SendFrameTiming.enabled { armAnchorSettleCheck(glide: edge.glide, requestedTop: requestedTop) }
            #endif
            return
        }
        // The send's first frame (the message, the reply's row, the emptied composer) is its
        // heaviest. Started in it, the glide's clock ran while that frame drew, and the message
        // stood still, then leapt to catch up. Started on the frame after, it moves from its
        // first step.
        edge.glide += 1
        let glide = edge.glide
        NextFrame.run {
            guard edge.glide == glide else { return }
            guard anchorKey != nil, !isScrolledByHand else {
                #if DEBUG
                if SendFrameTiming.enabled {
                    if isScrolledByHand { recordSendUserTakeover() } else { edge.clearSendLanding() }
                }
                #endif
                return endGlide()
            }
            #if DEBUG && os(iOS)
            FrameMonitor.shared.mark("send: glide starts")
            #endif
            #if DEBUG
            let requestedTop = SendFrameTiming.enabled ? edge.anchorTop.map { max(0, $0 - Self.landingGap) } : nil
            #endif
            #if os(macOS)
            if let anchorTop = edge.anchorTop,
               hold.glide(to: max(0, anchorTop - Self.landingGap), duration: Self.landingDuration, onComplete: {
                   guard edge.glide == glide else { return }
                   endGlide()
                   edge.pinned = true
                   #if DEBUG
                   if SendFrameTiming.enabled { armAnchorSettleCheck(glide: glide, requestedTop: requestedTop) }
                   #endif
               }) {
                return
            }
            #endif
            withAnimation(Self.landingMotion) { scrollToAnchor() }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(Self.landingDuration))
                guard edge.glide == glide else { return }
                endGlide()
                edge.pinned = true
                #if DEBUG
                if SendFrameTiming.enabled { armAnchorSettleCheck(glide: glide, requestedTop: requestedTop) }
                #endif
            }
        }
    }

    #if DEBUG
    private func recordSendAccepted() {
        guard isEnabled else { return }
        guard let claimed = SendFrameTiming.claimAcceptance(for: conversation) else {
            edge.sendGeneration = 0
            edge.timedTurnID = nil
            edge.clearSendLanding()
            return
        }
        edge.sendGeneration = claimed.generation
        edge.timedTurnID = claimed.turnID
        edge.sendAutoMoving = true
        edge.sendTarget = .none
    }

    private func recordAnchorLayoutIfMeasured() {
        guard isEnabled, SendFrameTiming.isCurrent(edge.sendGeneration), edge.sendAutoMoving else { return }
        // Only confirm layout when both anchor row and tail/runway geometry were measured for this
        // send (`tailEnd > anchorTop` rejects stale pre-send tail geometry). If the 300 ms
        // fallback fires without a measured anchor, suppress layout and settlement.
        guard let anchorTop = edge.anchorTop, let tailEnd = edge.tailEnd, tailEnd > anchorTop else {
            edge.clearSendLanding()
            return
        }
        SendFrameTiming.recordPhase(.layout, generation: edge.sendGeneration)
        edge.sendTarget = .anchor(ready: false, requestedTop: nil)
    }

    private func armAnchorSettleCheck(glide: Int, requestedTop: CGFloat?) {
        guard isEnabled,
              SendFrameTiming.isCurrent(edge.sendGeneration),
              edge.sendAutoMoving,
              case .anchor = edge.sendTarget
        else { return }
        edge.sendTarget = .anchor(ready: true, requestedTop: requestedTop)
        let gen = edge.sendGeneration
        NextFrame.run {
            guard edge.glide == glide, SendFrameTiming.isCurrent(gen) else { return }
            confirmSendSettledIfReached()
        }
    }

    private func beginBottomFollowTiming() {
        guard isEnabled, SendFrameTiming.isCurrent(edge.sendGeneration), edge.sendAutoMoving else { return }
        // Start with no geometry carried over from the previous message; `send.layout` and
        // `send.settled` wait for this send's own row layout and a consistent ScrollEdge snapshot.
        edge.sendTarget = .bottom(.init())
    }

    private func recordBottomLiveRowMeasured(_ frame: CGRect, for turnID: String) {
        guard isEnabled,
              SendFrameTiming.isCurrent(edge.sendGeneration),
              edge.sendAutoMoving,
              edge.timedTurnID == turnID,
              frame.height > 0,
              frame.maxY > 0,
              case .bottom(var bottom) = edge.sendTarget
        else { return }
        bottom.liveRowMaxY = frame.maxY
        if !bottom.layoutRecorded {
            bottom.layoutRecorded = true
            edge.sendTarget = .bottom(bottom)
            SendFrameTiming.recordPhase(.layout, generation: edge.sendGeneration)
        } else {
            edge.sendTarget = .bottom(bottom)
        }
        confirmSendSettledIfReached()
    }

    private func recordBottomTailMeasured(_ tailEnd: CGFloat?) {
        guard isEnabled,
              SendFrameTiming.isCurrent(edge.sendGeneration),
              edge.sendAutoMoving,
              let tailEnd,
              case .bottom(var bottom) = edge.sendTarget
        else { return }
        bottom.tailEnd = tailEnd
        edge.sendTarget = .bottom(bottom)
        confirmSendSettledIfReached()
    }

    private func recordSendScrollGeometry(contentHeight: CGFloat, distance: CGFloat) {
        guard isEnabled, SendFrameTiming.isCurrent(edge.sendGeneration), edge.sendAutoMoving else { return }
        if case .bottom(var bottom) = edge.sendTarget {
            bottom.scrollContentHeight = contentHeight
            bottom.scrollDistance = distance
            edge.sendTarget = .bottom(bottom)
        }
    }

    private func confirmSendSettledIfReached() {
        guard isEnabled, SendFrameTiming.isCurrent(edge.sendGeneration), edge.sendAutoMoving else {
            edge.clearSendLanding()
            return
        }
        guard !isScrolledByHand else { return }
        switch edge.sendTarget {
        case .none:
            return
        case .anchor(let ready, let requestedTop):
            guard ready, edge.pinned, holdsTurn, anchorKey != nil, let anchorTop = edge.anchorTop else { return }
            let currentTop = max(0, anchorTop - Self.landingGap)
            let targetTop = requestedTop ?? currentTop
            let reachedAnchor = abs(edge.top - targetTop) <= 4
                || abs(edge.top - currentTop) <= 4
                || (edge.top <= max(targetTop, currentTop) + 4 && (edge.distance + runway) <= 4)
            guard reachedAnchor else { return }
            let gen = edge.sendGeneration
            edge.clearSendLanding()
            SendFrameTiming.recordPhase(.settled, generation: gen)
        case .bottom(let bottom):
            guard bottom.layoutRecorded,
                  let liveRowMaxY = bottom.liveRowMaxY,
                  let contentHeight = bottom.scrollContentHeight,
                  let scrollDistance = bottom.scrollDistance,
                  isFollowing, !holdsTurn, lastShownKey == nil
            else { return }
            let requiredTail = max(liveRowMaxY, bottom.tailEnd ?? 0)
            let requiredHeight = requiredTail + runway + Self.bottomPadding - 2
            guard contentHeight >= requiredHeight, scrollDistance <= 4 else { return }
            let gen = edge.sendGeneration
            edge.clearSendLanding()
            SendFrameTiming.recordPhase(.settled, generation: gen)
        }
    }

    private func recordSendUserTakeover() {
        guard isEnabled, SendFrameTiming.isCurrent(edge.sendGeneration) else { return }
        let activeFollow = !holdsTurn && isFollowing && conversation.isWorking && edge.timedTurnID == conversation.liveTurnID
        guard edge.sendAutoMoving || activeFollow else { return }
        let gen = edge.sendGeneration
        edge.clearSendLanding()
        SendFrameTiming.recordPhase(.userTakeover, generation: gen)
    }
    #endif

    /// The message is at the top (or the person took over): the loops move again.
    private func endGlide() {
        hold.stopGlide()
        let wasGliding = edge.gliding
        edge.gliding = false
        if glidePause.isPaused {
            glidePause.isPaused = false
            FaceTicker.shared.endPause()
        }
        if wasGliding { updateRunway() }
    }

    private func cancelLanding() {
        edge.landing = false
        edge.landingArmed = false
        edge.landingFallback?.cancel()
    }

    /// The person scrolled while a message was on its way up: it stops where it is.
    private func abandonGlide() {
        cancelLanding()
        edge.glide += 1
        endGlide()
    }

    /// The newest turn's message to the top, a little under the bar. (A point scroll measures
    /// from under the top bar; scrolling to the message's id put it flush against the bar.)
    private func scrollToAnchor() {
        // Never measured (the message didn't show): the end, as before.
        guard let top = edge.anchorTop else { return scrollToLatest() }
        position.scrollTo(y: top - Self.landingGap)
    }

    /// The runway is the room under the top bar less what the newest turn already fills. It
    /// changes only below what's on screen, so it goes in without animation. Once it's in place,
    /// a pending glide goes.
    private func updateRunway() {
        // Once the glide is in flight, freeze runway resizing until `endGlide()`: the anchor
        // row's insertion scale shifts `anchorTop` by fractions of a point across frames, and
        // resizing `runwayRoom` mid-glide triggers full-transcript layout passes every frame.
        if edge.gliding && !edge.landing { return }
        var target: CGFloat = 0
        let room = edge.keyboardHiding || edge.room <= 0 ? edge.viewport : min(edge.room, edge.viewport)
        if anchorKey != nil, let top = edge.anchorTop, let end = edge.tailEnd, room > 0 {
            target = max(0, (room - (end - top)).rounded(.up))
        }
        if abs(target - runway) > 0.5 {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { runwayRoom.height = target }
            if edge.landing, edge.anchorTop != nil { edge.landingArmed = true }
        } else if edge.landing, edge.anchorTop != nil {
            land()
        }
    }

    /// What stays put when the content changes size: the bottom while following the end on the
    /// Mac (the content moves up in the same layout pass as it grows: a scroll request resolves
    /// against the previous frame, so following by scrolling trailed every change by a frame) and
    /// while earlier messages go in above with no row held (`heldKey`); the top otherwise
    /// (reading back, opening a fold, a held row moving the view itself).
    private var sizeChangeAnchor: UnitPoint {
        #if os(macOS)
        if isFollowing, !isScrolledByHand, !keepsTop, !holdsTurn { return .bottom }
        #endif
        return isPrepending && heldKey == nil ? .bottom : .top
    }

    /// Once things stop moving, make sure the end really is on the composer: a change that lands
    /// while a scroll is under way can leave it short.
    private func settleSoon() {
        edge.settle?.cancel()
        edge.settle = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, isFollowing, !isScrolledByHand, !keepsTop, !holdsTurn, !edge.landing, abs(edge.distance) > 1 else { return }
            withAnimation(followsAtOnce ? nil : .easeOut(duration: 0.24)) { scrollToLatest() }
        }
    }

    /// The shortest time between two follows of a growing reply: 15 a second.
    private static let followInterval = Duration.milliseconds(66)

    /// Follows the end now, or once the follow interval since the last one has passed. Changes in
    /// between are caught up by that one follow, which reads the end as it is then.
    private func followSoon() {
        let since = edge.lastFollow.map { ContinuousClock.now - $0 } ?? Self.followInterval
        guard since < Self.followInterval else {
            edge.pendingFollow?.cancel()
            edge.pendingFollow = nil
            follow()
            return
        }
        guard edge.pendingFollow == nil else { return }
        edge.pendingFollow = Task { @MainActor in
            try? await Task.sleep(for: Self.followInterval - since)
            guard !Task.isCancelled else { return }
            edge.pendingFollow = nil
            guard isFollowing, !isScrolledByHand, !keepsTop, !holdsTurn, !edge.landing, abs(edge.distance) > 0.5 else { return }
            follow()
        }
    }

    private func follow() {
        edge.lastFollow = .now
        if followsAtOnce {
            scrollToLatest()
        } else {
            withAnimation(.easeOut(duration: 0.24)) { scrollToLatest() }
        }
    }

    /// With Keep chat at bottom when sending on, the chat follows every send and every line of a
    /// reply. With Reduce Motion on as well, that follow goes at once rather than easing each time.
    private var followsAtOnce: Bool { keepsAtBottom && reduceMotion }

    private func scrollToLatest() {
        #if os(macOS)
        // The very end, above the composer: the bottom anchor holds on to the content only while
        // it's exactly there (the end marker sits the stack's bottom padding short of it).
        position.scrollTo(edge: .bottom)
        #else
        // The newest turn keeps its room after it (`runway`): the end of what's there goes on the
        // composer, not the end of the room. (A point scroll puts that point under the top bar.)
        if runway > 0, let end = edge.tailEnd, edge.container > 0 {
            position.scrollTo(y: end - edge.container)
            return
        }
        // The same request twice is no change to a scroll position, so a second follow while the
        // first is under way would be dropped: alternate between two anchors that mean the same.
        edge.flip.toggle()
        position.scrollTo(id: Self.endID, anchor: UnitPoint(x: edge.flip ? 0.5 : 0.25, y: 1))
        #endif
    }

    private struct CheckpointTrigger: Hashable {
        let chat: UUID
        let completed: Int
        let items: Int
        let working: Bool
        let liveEdits: Int
        let gateway: Bool
    }

    private var checkpointTrigger: CheckpointTrigger {
        CheckpointTrigger(
            chat: conversation.id, completed: conversation.completedTurns, items: conversation.items.count,
            // A mirror that changes only with the count: reading `live` here redrew the whole
            // transcript, and diffed every edit, on every streamed word.
            working: conversation.isWorking, liveEdits: conversation.liveEditedFiles,
            gateway: conversation.usesGateway
        )
    }

    private static func editsFiles(_ item: TranscriptItem) -> Bool {
        if case .assistant(let turn) = item { return !TurnFileEdits.paths(in: turn).isEmpty }
        return false
    }

    /// How rows come and go (`ConversationModel.animateRows` uses the same).
    static let rowsAnimation = Animation.smooth(duration: 0.36)

    @ViewBuilder
    private func row(for item: TranscriptItem, extraTeams: [String] = [], spokenReplies: Set<String> = [], latestReply: String? = nil) -> some View {
        switch item {
        case .user(let entry):
            if let answer = WidgetAnswer.parse(entry.text), !answer.mid.isEmpty {
                // A widget's answer shows as what was done, not as its message, and once: Try Again
                // sends the same one again (`docs/widgets.md` §5).
                if !conversation.widgetFacts.isRepeat(rowID: entry.id, of: answer) { ActionBubble(answer: answer) }
            } else if entry.isSteer {
                FollowUpBubble(text: entry.text, caption: .steerRead(after: nil))
            } else if let caption = conversation.caption(for: entry) {
                CaptionedUserRow(caption: caption) {
                    UserBubble(entry: entry, images: conversation.images(for: entry), conversation: conversation.isBotChat ? nil : conversation, reactions: conversation.reactions[entry.id] ?? [])
                }
            } else if let sender = entry.sender {
                AgentMessageRow(entry: entry, sender: sender, roster: workspace.roster)
            } else if let source = entry.delivery {
                RoutineDeliveryRow(entry: entry, source: source, openSource: routineOpener(for: source))
            } else if let command = command(in: entry) {
                CommandBubble(name: command.name, argument: command.argument, isBotChat: conversation.isBotChat)
            } else {
                UserBubble(entry: entry, images: conversation.images(for: entry), conversation: conversation.isBotChat ? nil : conversation, reactions: conversation.reactions[entry.id] ?? [])
                    .modifier(SpokenMark(isSpoken: SpokenMessages.shared.isSpoken(entry.id, session: conversation.sessionID)))
            }
        case .assistant(let turn):
            let note = conversation.deliveryNote
            let runWaits = conversation.runWaitsInQueue
            let isLive = turn.id == conversation.liveOutline?.id
            let row = TurnRow(
                listed: turn,
                conversation: conversation,
                isLive: isLive,
                onBranch: branchAction(for: turn.id),
                extraTeamIDs: extraTeams,
                memoryContext: MemoryNoteContext(workspace: workspace, conversation: conversation),
                rowKey: conversation.displayID(for: item),
                answersVoice: !spokenReplies.contains(turn.id) ? .none : turn.id == latestReply ? .latest : .earlier,
                delivery: isLive ? note : nil,
                runWaitsInQueue: isLive && runWaits
            )
            .equatable()
            #if DEBUG
            if SendFrameTiming.enabled {
                row.background {
                    if isLive, isEnabled {
                        SendLiveProbe(conversation: conversation, turnID: turn.id, edge: edge) { frame in
                            recordBottomLiveRowMeasured(frame, for: turn.id)
                        }
                    }
                }
            } else {
                row
            }
            #else
            row
            #endif
        case .notice(let notice) where notice.kind == "background-sent":
            if let caption = FollowUpRecord(text: notice.text, state: .background(answer: ""), turnID: nil).caption {
                FollowUpBubble(text: notice.text, caption: caption)
            }
        case .notice(let notice) where notice.kind == "background":
            BackgroundCard(prompt: conversation.backgroundResults[notice.id]?.prompt ?? "", answer: conversation.backgroundResults[notice.id]?.answer ?? notice.text)
        case .notice(let notice) where notice.question != nil:
            // A settled question no reply holds (its turn kept no words): it stands on its own.
            if let question = notice.question {
                SettledQuestionView(question: question, asker: conversation.askerName)
            }
        case .notice(let notice) where notice.kind.hasPrefix("receipt:"):
            ReceiptRow(notice: notice, conversation: conversation)
        case .notice(let notice) where notice.kind == Notice.compactionKind:
            CompactionDivider(summary: notice.text, date: notice.timestamp)
        case .notice(let notice) where !notice.work.isEmpty:
            FinishedWorkRow(
                notice: notice, botName: { conversation.botTitle($0) },
                listed: { conversation.processTracker[$0] },
                stepRow: { id in TranscriptBuilder.turn(startingProcess: id, in: conversation.rows)?.id },
                showRow: { conversation.flash($0) }
            )
        case .notice(let notice) where notice.kind == "failed_turn":
            FailedTurnRow(notice: notice)
        case .notice(let notice) where notice.kind == "restored":
            RestoredNoteRow(note: conversation.restoredNotes[notice.id] ?? RestoredNote(title: notice.text, details: [], warnings: []))
        case .notice(let notice):
            NoticeRow(notice: notice)
        case .command(let command):
            CommandRow(entry: command, isBotChat: conversation.isBotChat, job: conversation.job(forCommand: command.id),
                       setup: conversation.workspace?.setup, conversation: conversation)
        }
    }

    /// Opens a routine's delivery at its routine, in the Bot's Routines (`docs/chat.md` §2a).
    private func routineOpener(for source: DeliverySource) -> (() -> Void)? {
        guard case .routine(let name) = source, let bot = conversation.botName, let roster = workspace.roster else { return nil }
        return {
            roster.routinesFocus = name
            roster.routinesBot = bot
        }
    }

    /// A call's turns show in the chat while its card is open, unless the card holds the call's
    /// own lines; then only after a step there was tapped (`docs/voice.md` §4.3d).
    private func showsRows(of call: UUID, calls: [CallRecord]) -> Bool {
        guard openCalls.contains(call) else { return false }
        let keepsLines = calls.first { $0.id == call }?.lines?.isEmpty == false
        return !keepsLines || revealedCalls.contains(call)
    }

    /// A row of a call that ended: hidden behind the call's card unless its Transcript is open,
    /// with the card after the call's last row.
    @ViewBuilder
    private func callFolded(_ item: TranscriptItem, folds: CallFolding.Folds, calls: [CallRecord], @ViewBuilder row: () -> some View) -> some View {
        // A group, not a stack: a hidden row is no view at all, and `RowEdges` takes back its gap.
        Group {
            if folds.rows[item.id].map({ showsRows(of: $0, calls: calls) }) ?? true {
                row()
            }
            if let ids = folds.cardsAfter[item.id] { callCards(ids, calls: calls) }
        }
    }

    private func callCards(_ ids: [UUID], calls: [CallRecord]) -> some View {
        ForEach(ids.compactMap { id in calls.first { $0.id == id } }) { record in
            let id = record.id
            CallSummaryCard(
                record: record,
                showsTurns: Binding(get: { openCalls.contains(id) }, set: {
                    if $0 { openCalls.insert(id) } else { openCalls.remove(id); revealedCalls.remove(id) }
                }),
                onTalkAgain: { TalkCenter.shared.start(conversation: conversation, workspace: workspace) },
                onOpenTurn: { turnID in
                    revealedCalls.insert(id)
                    // Flashed on the next pass, once the call's turns are rows again.
                    Task { @MainActor in conversation.flash(turnID) }
                }
            )
        }
    }

    /// A reply's row. The running reply reads its turn from the chat here, so a streamed word
    /// redraws this row only: the list has it by its outline (`ConversationModel.listRows`),
    /// which holds still meanwhile. Every reply is this one view, so one that finishes keeps
    /// its place and its state.
    private struct TurnRow: View, Equatable {
        /// The stored reply, or the running one's outline.
        let listed: AssistantTurn
        let conversation: ConversationModel
        let isLive: Bool
        let onBranch: BranchAction?
        let extraTeamIDs: [String]
        let memoryContext: MemoryNoteContext?
        let rowKey: String
        /// The reply answers a voice message (`AssistantTurnView.answersVoice`).
        let answersVoice: AssistantTurnView.SpokenReply
        /// The running reply's message on its way (`ConversationModel.deliveryNote`), handed in
        /// rather than read here: the note can change while this row is being drawn, and the Mac's
        /// row then missed it and said "Thinking…" while the message waited for the gateway.
        let delivery: ConversationModel.Delivery?
        /// The API server holds the running reply's run behind another turn, handed in the same way.
        let runWaitsInQueue: Bool
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.listed == rhs.listed && lhs.conversation === rhs.conversation && lhs.isLive == rhs.isLive
                && lhs.onBranch == rhs.onBranch && lhs.extraTeamIDs == rhs.extraTeamIDs
                && lhs.memoryContext == rhs.memoryContext && lhs.rowKey == rhs.rowKey
                && lhs.answersVoice == rhs.answersVoice && lhs.delivery == rhs.delivery
                && lhs.runWaitsInQueue == rhs.runWaitsInQueue
        }

        var body: some View {
            let turn = isLive ? conversation.liveTurn ?? listed : listed
            // Every chat, a Bot's included, shows the header's live line from the moment the
            // message goes: no typing bubble, never an empty gap. Until Hermes has the message it
            // says so ("Waiting for MacBook Pro…"), then "Thinking…" (`docs/chat.md` §4, §4a).
            let delivery = isLive && turn.answer.isEmpty && turn.steps.isEmpty ? self.delivery : nil
            // The API server holds the run behind another turn in this chat (`turnHeaderQueued`).
            let queuedRun = isLive && runWaitsInQueue ? String(localized: "Queued behind another turn") : nil
            AssistantTurnView(
                turn: turn,
                pendingSteers: turn.id == conversation.liveTurnID ? conversation.followUps.filter { $0.state == .steerWaiting && $0.turnID == turn.id } : [],
                status: turn.isWorking ? delivery.map {
                    TranscriptView.words(for: $0, gateway: conversation.gatewayName, transcribing: conversation.isTranscribingVoice)
                } ?? queuedRun ?? conversation.liveStatus : nil,
                statusWaits: delivery == .waiting,
                waitsForAnswer: isLive && turn.isWorking && !conversation.requests.isEmpty,
                isStopping: turn.isWorking && conversation.isStopping,
                onBranch: onBranch,
                extraTeamIDs: extraTeamIDs,
                memoryContext: memoryContext,
                rowKey: rowKey,
                answersVoice: answersVoice,
                asker: conversation.askerName,
                // The failure row under this reply says why, once (`run.failed`).
                failureBelow: conversation.turnError?.turnID == turn.id && !conversation.isWorking
            )
            .equatable()
        }
    }

    /// What the live line says while the message is on its way: a voice message without words
    /// is transcribed first (`docs/voice.md` §2).
    static func words(for delivery: ConversationModel.Delivery, gateway: String, transcribing: Bool = false) -> String {
        switch delivery {
        case .sending where transcribing: String(localized: "Transcribing…")
        case .sending: String(localized: "Sending…")
        case .waiting: String(localized: "Waiting for \(gateway)…")
        }
    }

    /// A message that is a command renders as a command card: kept from when it was sent, or
    /// a leading `/word` the app or gateway knows in text from another client.
    private func command(in entry: UserEntry) -> MessageParts.Command? {
        if let parts = entry.parts { return parts.command }
        guard entry.skillNames.isEmpty, entry.fileNames.isEmpty, let parsed = SlashCommands.parse(entry.text) else { return nil }
        if conversation.slashCatalog?.skillNames.contains(parsed.name) == true { return nil }
        if SlashCommands.known(parsed.name) != nil || conversation.slashCatalog?.commands.contains(where: { $0.name == parsed.name }) == true {
            return MessageParts.Command(name: parsed.name, argument: parsed.argument)
        }
        return nil
    }

    /// Holds the conversation, not a fresh closure, so finished turns compare equal and don't
    /// re-render while a reply streams.
    private func branchAction(for itemID: String) -> BranchAction? {
        guard !conversation.isBotChat else { return nil } // Bot Chats are one conversation
        guard let key = conversation.stableKey, workspace.session(forKey: key) != nil,
              workspace.capabilities?.features.sessionFork != false || conversation.canBranchFromPoint
        else { return nil }
        // Asked for every reply on screen: the stored rows are walked once per change of them.
        let items = conversation.items
        let latest = conversation.transcriptFacts.latestStoredReply.value(for: conversation.rowsVersion) {
            items.last { if case .assistant = $0 { true } else { false } }?.id
        }
        return BranchAction(conversation: conversation, itemID: itemID, isLatest: latest == itemID)
    }
}

// MARK: - Unread (`docs/inbox.md` §4)

extension TranscriptView {
    /// The transcript's part of the inbox (`docs/inbox.md` §4), applied apart so the body stays
    /// quick to type-check.
    struct InboxBehaviour: ViewModifier {
        let view: TranscriptView
        let rowCount: Int
        let rowsChange: RowsChange

        func body(content: Content) -> some View {
            view.inbox(content, rowCount: rowCount, rowsChange: rowsChange)
        }
    }

    /// What changes the messages below: new rows at the end, a reply ending (anywhere: replies
    /// can end out of order), a turn starting or stopping here or elsewhere.
    struct RowsChange: Hashable {
        let count: Int
        let lastRowID: String?
        let completedTurns: Int
        let isWorking: Bool
        let runsElsewhere: Bool
    }

    fileprivate func inbox(_ content: some View, rowCount: Int, rowsChange: RowsChange) -> some View {
        content
            // A tick when messages arrive below, never as they're seen (`docs/inbox.md` §4).
            .sensoryFeedback(.selection, trigger: below.arrivals) { old, new in isEnabled && new > old }
            .sensoryFeedback(.impact(weight: .light), trigger: jumps)
            // The rows changed while the reader is up in the history: the pill counts every new
            // message below, however many came at once and in whatever order their replies ended.
            .onChange(of: rowsChange) {
                guard !isFollowing else { return }
                updateBelow { $0.update(rows: pillRows, visible: settled ? edge.visibleKeys : []) }
            }
            // What's on screen: the line's messages count as seen as they come into view, and this
            // device remembers how far it got (`docs/inbox.md` §4).
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.4) { keys in
                sawRows(keys)
            }
            // What's on screen as the chat appears counts from then.
            .onChange(of: settled) { _, shown in
                if shown { sawRows(edge.visibleKeys) }
            }
            // Read on the gateway once the newest message has been on screen for a second.
            .task(id: ReadTrigger(atEnd: isFollowing && settled, rows: rowCount, active: scenePhase == .active && isReadingWindow && isOpen,
                                  front: workspace.unread.frontMoves,
                                  lastActive: conversation.stableKey.flatMap { workspace.session(forKey: $0)?.lastActive }
                                    ?? conversation.botName.flatMap { workspace.roster?.bot(named: $0)?.lastActive })) {
                guard isFollowing, settled, scenePhase == .active, isReadingWindow, isOpen else { return }
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, isFollowing else { return }
                markRead()
            }
            // VoiceOver hears the turn three times: "Ada is thinking", "Replying", "Reply finished".
            // Never each step, never the words as they stream (`docs/chat.md` §4a).
            .onChange(of: replyPhase) { old, new in
                guard isEnabled, let words = ReplyPhase.announcement(from: old, to: new, name: botTitle ?? "Hermes") else { return }
                // `-HERMES_LOAD_LOG` lists what each chat said, so a hidden one shows it said nothing.
                LoadTrace.mark(conversation.stableKey, "announced \(words)")
                AccessibilityNotification.Announcement(words).post()
            }
            .onChange(of: conversation.flashRequest) { _, request in
                guard let request, let item = conversation.rows.first(where: { $0.id == request.rowID }) else { return }
                #if os(macOS)
                // The same chat in two windows: only the one the request names moves.
                if let window = request.window, window != router?.windowID { return }
                #endif
                Task {
                    await land(on: item, scrolls: request.why.scrolls(rowOnScreen: isRowVisible(request.rowID)),
                               animated: request.animated)
                }
            }
            .onChange(of: conversation.jumpToLatestRequests) { jumpToEnd() }
            .onChange(of: isFollowing, initial: true) { _, following in
                if conversation.isReadingBack == following { conversation.isReadingBack = !following }
                // Following the end, nothing is below. Leaving it, what was there is seen.
                if following { updateBelow { $0.follow() } } else { updateBelow { $0.leave(rows: pillRows) } }
            }
            .accessibilityRotor("Unread") {
                ForEach(unreadRotorKeys, id: \.self) { key in
                    AccessibilityRotorEntry(Text(key == unreadRotorKeys.first && divider != nil ? "New messages" : "New message"), id: key)
                }
            }
            .environment(\.quoteActions, QuoteActions(reply: { item, author, passage in
                conversation.reply(to: item.id, author: author, passage: passage)
            }, choose: { item, author, text in
                choosingQuote = QuoteChoice(item: item, author: author, text: text)
            }, select: { author, text in
                selectingText = SelectTextChoice(author: author, text: text)
            }, jump: { rowID in
                guard let item = conversation.rows.first(where: { $0.id == rowID }) else { return }
                Task { await land(on: item) }
            }, assistantName: botTitle ?? "Hermes", chat: conversation.inboxKey))
            #if os(macOS)
            .environment(\.selectedReplyWords, conversation.selectedWords)
            #endif
            .sheet(item: $choosingQuote) { choice in
                ChooseQuoteSheet(author: choice.author, text: choice.text) { passage in
                    conversation.reply(to: choice.item.id, author: choice.author, passage: passage)
                }
            }
            #if os(iOS)
            .sheet(item: $selectingText) { choice in
                SelectTextSheet(author: choice.author, text: choice.text)
            }
            // On iPhone and iPad SwiftUI's text selection stays off: every selectable text made
            // laying out a chat a fifth heavier as it opened and scrolled. A long press on a
            // finished reply's words selects them in place through a text view made for that
            // press instead (`ReplySelection`, `docs/chat.md` §3), and Select Text in its menu
            // still opens the whole reply.
            .environment(\.selectsText, Self.selectsInPlace)
            #endif
            .onDisappear(perform: rememberPlace)
    }

    struct ReadTrigger: Hashable {
        let atEnd: Bool
        let rows: Int
        let active: Bool
        /// A Mac unlocked or woken changes nothing else here.
        let front: Int
        let lastActive: Date?
    }

    struct QuoteChoice: Identifiable {
        let item: TranscriptItem
        let author: String
        let text: String
        var id: String { item.id }
    }

    /// Debug `-HERMES_INLINE_SELECTION YES` selects in place as before, to measure the difference.
    private static var selectsInPlace: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "HERMES_INLINE_SELECTION")
        #else
        false
        #endif
    }

    struct SelectTextChoice: Identifiable {
        let author: String
        let text: String
        var id: String { text }
    }

    /// What the pill says: new messages below (the first tap goes to the first of them), else
    /// the running turn, else the arrow.
    fileprivate var pill: JumpPill {
        JumpPill.choose(mention: nil, newCount: below.count, firstNewRowID: below.first,
                        isLive: conversation.isWorking || conversation.runsElsewhere, toEnd: below.nextTapGoesToEnd)
    }

    /// The chat's rows as the pill reads them, under the identity each is drawn with (it holds
    /// while a reply settles into the stored one).
    fileprivate var pillRows: [PillRow] {
        conversation.rows.map { PillRow($0, key: conversation.displayID(for: $0)) }
    }

    /// Changes the messages below, and the view only when they changed.
    fileprivate func updateBelow(_ change: (inout NewMessagesBelow) -> Void) {
        var next = below
        change(&next)
        if next != below { below = next }
    }

    fileprivate static func activityLine(_ conversation: ConversationModel, _ workspace: BotWorkspace) -> ActivityLine? {
        guard conversation.isWorking || conversation.runsElsewhere, let key = conversation.inboxKey else { return nil }
        return workspace.activity.line(for: key)
    }

    /// The pill reads the activity line itself: it changes as the turn works, and read by the
    /// transcript it redrew the whole list each time.
    private struct ActivityJumpPill: View {
        let pill: JumpPill
        let conversation: ConversationModel
        let workspace: BotWorkspace
        let face: BotAppearance?
        let action: () -> Void

        var body: some View {
            JumpPillView(pill: pill, activity: TranscriptView.activityLine(conversation, workspace), face: face, action: action)
        }
    }

    /// Where the running turn is, for VoiceOver: thinking once Hermes has the message, then
    /// replying.
    fileprivate var replyPhase: ReplyPhase {
        if conversation.isReplying { return .replying }
        return conversation.turnMood == .idle ? .idle : .thinking
    }

    /// The Bot's name in its chat.
    fileprivate var botTitle: String? {
        conversation.botName.flatMap { workspace.roster?.bot(named: $0)?.title }
    }

    /// A Bot chat's pill leads with its face (`newMessagesPillBot`).
    fileprivate var botFace: BotAppearance? {
        guard let name = conversation.botName, let roster = workspace.roster, let bot = roster.bot(named: name) else { return nil }
        return roster.appearance(for: bot)
    }

    fileprivate var unreadRotorKeys: [String] {
        var keys = below.keys
        if let divider, let row = conversation.listRows.first(where: { $0.id == divider.rowID }) {
            let key = conversation.displayID(for: row)
            if !keys.contains(key) { keys.insert(key, at: 0) }
        }
        return keys
    }

    /// The pill: to the first new message, then (or with nothing new) to the end.
    fileprivate func jump() {
        jumps += 1
        var next = below
        let target = next.tap()
        below = next
        switch target {
        case .row(let key): reveal(key)
        case .end: jumpToEnd()
        }
    }

    /// The end of the chat, following it again: what's there is read (⌘↓, the pill).
    fileprivate func jumpToEnd() {
        isFollowing = true
        holdsTurn = false
        updateBelow { $0.follow() }
        if lastShownKey != nil {
            showEndPage()
        } else {
            withAnimation(Theme.spring) { scrollToLatest() }
        }
        markRead()
    }

    /// A row (by the key it's drawn under) a quarter of the way down, brought into the window
    /// first. A row that's gone takes the reader to the end rather than nowhere.
    fileprivate func reveal(_ key: String) {
        let all = conversation.rows
        guard let index = all.firstIndex(where: { conversation.displayID(for: $0) == key }) else { return jumpToEnd() }
        bringIntoWindow(index, of: all)
        isFollowing = false
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { position.scrollTo(id: key, anchor: UnitPoint(x: 0.5, y: 0.25)) }
            try? await Task.sleep(for: .milliseconds(450))
            followIfAtEnd()
            dropBelow()
            dropAbove()
        }
    }

    /// A scroll the app made (not the reader) that ended at the end: the chat follows again,
    /// and what's there is read a second later.
    fileprivate func followIfAtEnd() {
        guard !isFollowing, !isScrolledByHand, edge.distance <= 72, lastShownKey == nil else { return }
        isFollowing = true
    }

    fileprivate func isRowVisible(_ rowID: String) -> Bool {
        guard let item = conversation.rows.first(where: { $0.id == rowID }) else { return false }
        return edge.visibleKeys.contains(conversation.displayID(for: item))
    }

    /// Rows came on screen: the new ones above them count as seen, and this device remembers how
    /// far it got.
    fileprivate func sawRows(_ keys: [String]) {
        edge.visibleKeys = keys
        // Laid out out of sight while the chat opens isn't seen.
        guard settled, !keys.isEmpty else { return }
        let rows = conversation.rows
        let shown = Set(keys)
        guard let lastIndex = rows.lastIndex(where: { shown.contains(conversation.displayID(for: $0)) }) else { return }
        if let chat = conversation.inboxKey, isOpen {
            let previous = workspace.unread.seenThrough(chat).flatMap { id in rows.lastIndex { $0.id == id } } ?? -1
            if lastIndex > previous { workspace.unread.setSeenThrough(chat, rowID: rows[lastIndex].id) }
        }
        if !isFollowing { updateBelow { $0.update(rows: pillRows, visible: keys) } }
    }

    /// Read on the gateway: the newest message has been on screen for a second in the window in
    /// front, or the reader jumped to it; a Bot Chat too, also while the Bot works (`docs/inbox.md`
    /// §4). Opening a chat partway up, a window behind another, a locked Mac or a chat backed out
    /// of reads nothing.
    fileprivate func markRead() {
        guard let key = conversation.inboxKey, BotRoster.isInFront, isReadingWindow, isOpen else { return }
        if let last = conversation.rows.last { workspace.unread.setSeenThrough(key, rowID: last.id) }
        workspace.unread.markRead(key)
    }

    /// Opens at the New Messages line, a quarter of the way down, with a little of what was read
    /// above it; when everything new fits, at the end with the line in view. Returns whether the
    /// chat opened at the line.
    fileprivate func openAtNew(_ opening: UnreadStore.Opening) async -> Bool {
        var marker = NewMessagesMarker.find(in: conversation.rows, since: opening.since, seenThrough: opening.seenThrough)
        // The rows this device kept may stop short of what's new: give the gateway a moment.
        var waited = 0
        while marker == nil, conversation.loadState != .loaded, waited < 1200, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(100))
            waited += 100
            marker = NewMessagesMarker.find(in: conversation.rows, since: opening.since, seenThrough: opening.seenThrough)
        }
        LoadTrace.mark(conversation.stableKey, "new messages line: \(marker.map { "above \($0.rowID), \($0.count) new" } ?? "none") in \(conversation.rows.count) rows")
        guard let marker, !Task.isCancelled else { return false }
        let all = conversation.rows
        guard let index = all.firstIndex(where: { $0.id == marker.rowID }) else { return false }
        divider = marker
        guard openChatsAt == .firstUnread else { return false }
        // The line and every message after it are new, until they're seen.
        updateBelow { $0.open(at: conversation.displayID(for: all[index]), rows: pillRows) }
        // The whole page goes in at once, so filling the window later doesn't move the line.
        let windowStart = min(index, max(0, all.count - Self.pageSize))
        if windowStart < firstShownIndex(in: all) {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { firstShownKey = conversation.displayID(for: all[windowStart]) }
        }
        // A lot new: a page past the line to begin with; the rest comes in as it's read.
        if index + Self.pageSize + Self.keptBeyond < all.count - 1 {
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { lastShownKey = conversation.displayID(for: all[index + Self.pageSize]) }
        }
        isFollowing = false
        for _ in 0..<12 where edge.dividerTop == nil {
            try? await Task.sleep(for: .milliseconds(16))
        }
        try? await Task.sleep(for: .milliseconds(16))
        guard let top = edge.dividerTop else { return false }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { position.scrollTo(y: max(0, top - edge.container * 0.25)) }
        try? await Task.sleep(for: .milliseconds(60))
        // Everything new fits on screen: open at the end; the line is still there.
        if let end = edge.tailEnd, end - top <= edge.container - 24 {
            isFollowing = true
            withTransaction(instant) { scrollToLatest() }
            try? await Task.sleep(for: .milliseconds(60))
        }
        followIfAtEnd()
        return true
    }

    /// Opens where the chat was left scrolled up (`docs/inbox.md` §4).
    fileprivate func openWhereLeft() async -> Bool {
        guard let key = conversation.inboxKey, let rowID = workspace.unread.scrollRow(key) else { return false }
        let all = conversation.rows
        guard let index = all.firstIndex(where: { $0.id == rowID }) else { return false }
        let windowStart = min(index, max(0, all.count - Self.pageSize))
        var instant = Transaction()
        instant.disablesAnimations = true
        if windowStart < firstShownIndex(in: all) {
            withTransaction(instant) { firstShownKey = conversation.displayID(for: all[windowStart]) }
        }
        // A page past it, not every row to the end (`lastShownKey`).
        if index + Self.pageSize < all.count - 1 {
            withTransaction(instant) { lastShownKey = conversation.displayID(for: all[index + Self.pageSize]) }
        }
        isFollowing = false
        try? await Task.sleep(for: .milliseconds(16))
        withTransaction(instant) { position.scrollTo(id: conversation.displayID(for: all[index]), anchor: .top) }
        try? await Task.sleep(for: .milliseconds(60))
        return true
    }

    /// What brings the chat back to a turn. Beside the body, which type-checks too slowly with it.
    fileprivate var deepReturnLander: some View {
        // How far into the turn the view has scrolled. The conversation keeps this closure, so it
        // holds the tracker alone: the view itself would hold the conversation back.
        DeepReturnLander(conversation: conversation, settled: settled, offset: { [edge] turnID in
            edge.turnFrames[turnID].map { DeepReturnAnchor.offset(viewTop: edge.top, turnTop: $0) }
        }, land: { await landOnDeepReturn(opening: false) })
    }

    /// Back to Turn N: the view goes where it was on that turn when its Board card was opened, and
    /// the focus to the row that opened it. A chat just opening is shown once it's there. One
    /// that's on screen scrolls, or is there at once under Reduce Motion and Low Power Mode.
    fileprivate func landOnDeepReturn(opening: Bool) async -> Bool {
        guard let model = conversation.workspace?.deepReturn, let landing = model.pendingLanding(in: conversation) else { return false }
        let all = conversation.rows
        guard let index = all.firstIndex(where: { landing.isOn($0) }) else { return false }
        let turnID = all[index].id
        let key = conversation.displayID(for: all[index])
        let behavior = model.behavior(for: landing, reduceMotion: reduceMotion)
        let duration = opening ? 0 : behavior.durationMilliseconds
        func move(_ scroll: () -> Void) {
            if duration == 0 {
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant, scroll)
            } else {
                withAnimation(.smooth(duration: Double(duration) / 1000), scroll)
            }
        }
        bringIntoWindow(index, of: all)
        isFollowing = false
        holdsTurn = false
        if opening || edge.turnFrames[turnID] == nil {
            // On screen first, where the turn says where it is. A place it already gave is kept: it
            // speaks up again only when it moves.
            try? await Task.sleep(for: .milliseconds(16))
            var instant = Transaction()
            instant.disablesAnimations = true
            withTransaction(instant) { position.scrollTo(id: key, anchor: .top) }
            try? await Task.sleep(for: .milliseconds(50))
        }
        var waited = 0
        while edge.turnFrames[turnID] == nil, waited < 2000, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            waited += 16
        }
        // Again once it's there: rows measured on the way can still move the turn a little.
        for _ in 0..<3 {
            guard !Task.isCancelled else { return false }
            guard let turnTop = edge.turnFrames[turnID], let top = landing.anchor?.viewTop(turnTop: turnTop) else {
                move { position.scrollTo(id: key, anchor: .center) }
                break
            }
            if abs(edge.top - top) < 1 { break }
            move { position.scrollTo(y: top) }
            try? await Task.sleep(for: .milliseconds(duration + 50))
            if isScrolledByHand { break }
        }
        guard !Task.isCancelled else { return false }
        model.landingArrived(landing)
        AccessibilityNotification.Announcement(behavior.voiceOverAnnouncement).post()
        return true
    }

    /// Leaving: a chat left scrolled up opens there next time.
    fileprivate func rememberPlace() {
        hold.stopGlide()
        if glidePause.isPaused {
            glidePause.isPaused = false
            FaceTicker.shared.endPause()
        }
        guard let key = conversation.inboxKey else { return }
        guard !isFollowing, let top = edge.visibleKeys.first,
              let item = conversation.rows.first(where: { conversation.displayID(for: $0) == top }) else {
            workspace.unread.setScrollRow(key, rowID: nil)
            return
        }
        workspace.unread.setScrollRow(key, rowID: item.id)
    }
}

/// Reply with a quote from a message (`docs/inbox.md` §4): the menu's Reply, a swipe, or chosen
/// words; and a quote's way back to its passage.
struct QuoteActions: Equatable {
    var reply: @MainActor (TranscriptItem, String, String) -> Void = { _, _, _ in }
    var choose: @MainActor (TranscriptItem, String, String) -> Void = { _, _, _ in }
    /// Select Text: a reply's words in a sheet to select and copy (author, text).
    var select: @MainActor (String, String) -> Void = { _, _ in }
    var jump: @MainActor (String) -> Void = { _ in }
    /// Who the assistant's replies are from: "Hermes", or the Bot.
    var assistantName = "Hermes"
    /// The chat this is, for where its quotes came from (`QuoteMemory`).
    var chat: String?
    /// Off outside a transcript (previews, the welcome tour).
    var isEnabled = true

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

extension EnvironmentValues {
    @Entry var quoteActions = QuoteActions(isEnabled: false)
}

/// "Today 09:41" between turns (`dateSeparator`).
private struct DateSeparator: View {
    let date: Date

    private var label: String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: "Today \(time)") }
        if calendar.isDateInYesterday(date) { return String(localized: "Yesterday \(time)") }
        if let days = calendar.dateComponents([.day], from: date, to: .now).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide).hour().minute())
        }
        return date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .foregroundStyle(Theme.tertiaryText)
            .frame(maxWidth: .infinity)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct NoticeRow: View {
    let notice: Notice

    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            Text(notice.text)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.tertiaryText)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.vertical, 4)
    }
}

/// A stored turn that didn't finish (`failed_turn`). Its sentence says what to check before
/// sending again, so it shows whole, not cut to a notice's two lines.
private struct FailedTurnRow: View {
    let notice: Notice

    var body: some View {
        Label {
            Text(notice.text)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.warning)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }
}

/// The transcript takes the space it's offered without measuring its rows. Asked for a size
/// without one (the Mac window works out its minimum and maximum on every layout pass), a scroll
/// view measures all of its content: in a long chat, much of each frame while a reply streamed in
/// or a message went out.
private struct TakesOfferedSize: ViewModifier {
    func body(content: Content) -> some View {
        OfferedSize { content }
    }

    private nonisolated struct OfferedSize: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            proposal.replacingUnspecifiedDimensions(by: CGSize(width: 320, height: 320))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        }

        // The stack around the transcript asks where its alignment guides are while measuring,
        // and by default a layout finds out by placing its content: the whole chat laid out again
        // several times a redraw while a reply streamed. A scroll view has no guides to pass up.
        func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
            nil
        }

        func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
            nil
        }
    }
}

/// The chat's content, its height rounded up to a whole point on the Mac. When the content's
/// height changes by a fraction of a point, `NSClipView` keeps its place by moving the view half
/// a point (`_reflectDocumentViewFrameChange`), and reading back far moved it up to nine times a
/// run. Whole points leave one such move a run; a slow frame can still show up to 3 points.
private struct WholePointHeight: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        Rounded { content }
        #else
        content
        #endif
    }

    private nonisolated struct Rounded: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let content = subviews.first else { return .zero }
            let size = content.sizeThatFits(proposal)
            return CGSize(width: size.width, height: size.height.rounded(.up))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
        }

        // Asked by default, the content would be laid out again to find its guides: the whole
        // chat. A scroll view's content has none to pass up.
        func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
            nil
        }

        func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
            nil
        }
    }
}

/// A row that takes its height gradually as it appears: the space for it opens over the
/// animation instead of in one frame. The row itself is laid out at full size from the start.
struct GrowIn: ViewModifier, Animatable {
    var progress: Double

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        HeightFraction(fraction: progress) { content }
    }
}

extension AnyTransition {
    static let growIn = AnyTransition.modifier(active: GrowIn(progress: 0), identity: GrowIn(progress: 1))
}

/// The places in the transcript VoiceOver is asked onto, or reported on: the loading row above
/// its rows, and the element of the row it lands on (`VoiceOverLandingTarget`).
nonisolated enum VoiceOverSpot: Hashable {
    case loading
    case row(String)
}

/// VoiceOver's landing on a row after rows went in under it on the loading row
/// (`landVoiceOver`, `docs/chat.md` §1). The transcript hands it to that row only, and the row's
/// last element takes it (`VoiceOverLandingTarget`): VoiceOver focuses elements, so a focus
/// asked of the row's container never takes.
@MainActor final class VoiceOverLandingCue {
    /// The row VoiceOver lands on.
    let key: String
    /// The transcript's one VoiceOver focus state, which the row's element binds to `.row(key)`.
    let focus: AccessibilityFocusState<VoiceOverSpot?>.Binding
    /// VoiceOver is still on the loading row.
    let stillOnLoading: () -> Bool
    /// The element asked, or found VoiceOver had moved on.
    let landed: (VoiceOverLandingCue) -> Void
    /// Brings the element on screen before it asks, given its top in the content's coordinates.
    let reveal: (CGFloat) -> Void
    /// An element of the row took it: a row asks once, from its last element.
    private(set) var isTaken = false

    init(key: String, focus: AccessibilityFocusState<VoiceOverSpot?>.Binding, stillOnLoading: @escaping () -> Bool,
         landed: @escaping (VoiceOverLandingCue) -> Void, reveal: @escaping (CGFloat) -> Void) {
        self.key = key
        self.focus = focus
        self.stillOnLoading = stillOnLoading
        self.landed = landed
        self.reveal = reveal
    }

    func take() -> Bool {
        guard !isTaken else { return false }
        isTaken = true
        return true
    }
}

extension EnvironmentValues {
    /// Set only on the transcript row VoiceOver lands on (`VoiceOverLandingCue`).
    @Entry var voiceOverLanding: VoiceOverLandingCue? = nil
    /// The views below hold their row's last element in reading order, where VoiceOver lands
    /// (`VoiceOverLandingTarget`). A row sets it on the one part it ends with; each stack passes
    /// it on to its last part only.
    @Entry var voiceOverLandingEnds = false
}

/// Passes `voiceOverLandingEnds` on to the last of several parts only.
struct VoiceOverLandingEnds: ViewModifier {
    let isLast: Bool
    @Environment(\.voiceOverLandingEnds) private var ends

    func body(content: Content) -> some View {
        content.environment(\.voiceOverLandingEnds, ends && isLast)
    }
}

/// The element VoiceOver lands on in a transcript row: its last in reading order, the one a
/// swipe back from the row below reaches first (a message; a reply's last action or note, else
/// its last paragraph, heading or list item, else its work line). A reply with words lands on its
/// actions whatever its last block is, code and tables too; a reply that is only a widget lands
/// on the widget's title, or its one line; a reply the app lost track of lands on that line
/// (`AssistantTurn.landing`). That end of the row is just above where the reader was, so it's on
/// screen while the view holds still; an element that isn't (a widget's title, under the top
/// bar) has the view move down just enough to show it before it asks, because VoiceOver doesn't
/// take a move to an element off screen. Exactly one element per row asks, where
/// `voiceOverLandingEnds` says its part ends the row and `isLast` says it ends its part, and it
/// is a single element, never a stack: focus asked of a container never takes. It asks once the
/// row is drawn, a frame after the update that draws it, and only while VoiceOver is still on
/// the loading row (or was when the row went, the first message in), so a reader who moved on
/// stays where they went. While VoiceOver is on the loading row it doesn't take the move; once
/// it has finished with that row, about 2.9 s in, it makes the last move asked of it, so the
/// element must be on screen then. The element asks up to three times, half a second apart, and
/// stops once VoiceOver is on it or has left the loading row.
///
/// The element binds to the transcript's focus state (`VoiceOverSpot`) from the cue, and keeps
/// that binding once it has it. Until then it binds to a state of its own that nothing asks
/// for: the focus modifier is always there and only its binding changes, because adding it
/// with the cue would make the element a new one in the update that hands it the cue, just
/// before it asks.
struct VoiceOverLandingTarget: ViewModifier {
    /// Whether this element is the last of its part (only the row's last element asks).
    var isLast = true
    @Environment(\.voiceOverLandingEnds) private var ends
    @Environment(\.voiceOverLanding) private var cue
    /// Only VoiceOver lands on a row, so without it the element doesn't track where it sits:
    /// every row's last element did, on every scroll (`docs/chat.md` §3c.10).
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var bound: Bound?
    @AccessibilityFocusState private var unbound: VoiceOverSpot?
    /// Where the element starts in the transcript's content, kept out of the view's state so a
    /// row moving doesn't redraw it.
    @State private var top = Top()

    private final class Top {
        var value: CGFloat?
    }

    private struct Bound {
        let focus: AccessibilityFocusState<VoiceOverSpot?>.Binding
        let key: String
    }

    func body(content: Content) -> some View {
        if ends && isLast && voiceOver {
            content
                .accessibilityFocused(bound?.focus ?? $unbound, equals: .row(bound?.key ?? ""))
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TranscriptView.contentSpace)).minY } action: { [top] in
                    top.value = $0
                }
                .onChange(of: cue.map(ObjectIdentifier.init), initial: true) {
                    guard let cue, cue.take() else { return }
                    bound = Bound(focus: cue.focus, key: cue.key)
                    ask(cue, tries: 3)
                }
        } else {
            content
        }
    }

    private func ask(_ cue: VoiceOverLandingCue, tries: Int) {
        NextFrame.run {
            guard cue.stillOnLoading() else { return cue.landed(cue) }
            if let top = top.value { cue.reveal(top) }
            cue.focus.wrappedValue = .row(cue.key)
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(500))
                let on = cue.focus.wrappedValue == .row(cue.key)
                if on || tries <= 1 { cue.landed(cue) } else { ask(cue, tries: tries - 1) }
            }
        }
    }
}

/// `pinSourceJumpHighlight`: the reply Jump to Source landed on, on a raised card with a 1.5 pt
/// ink outline, where it came from above it (`docs/inspector.md` §2.11). Applied to every reply,
/// so a row keeps its identity as the outline comes and goes.
private struct SourceReturnFrame: ViewModifier {
    let returned: InspectorModel.SourceReturn?
    /// The halo around the outline, fading out over 0.6 s after the jump.
    let settling: Bool
    let focus: AccessibilityFocusState<Bool>.Binding

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
        let on = returned != nil
        VStack(alignment: .leading, spacing: on ? 8 : 0) {
            if let returned {
                Text(returned.label)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: on ? 10 : 0) {
                if let returned {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            SourceReturnHeader(returned: returned)
                            Spacer(minLength: 8)
                            if let badge = returned.badge { PinBadge(text: badge, isUpdated: true) }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            SourceReturnHeader(returned: returned)
                            if let badge = returned.badge { PinBadge(text: badge, isUpdated: true) }
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel([returned.label, returned.badge].compactMap { $0 }.joined(separator: ", "))
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused(focus)
                }
                content
            }
            .padding(on ? 12 : 0)
            .background {
                if on { shape.fill(Theme.surfaceRaised) }
            }
            .overlay {
                if on {
                    ZStack {
                        shape.stroke(Theme.ink.opacity(0.2), lineWidth: 8).opacity(settling ? 1 : 0)
                        shape.strokeBorder(Theme.ink, lineWidth: 1.5)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }
}

private struct SourceReturnHeader: View {
    let returned: InspectorModel.SourceReturn

    var body: some View {
        Label("Source turn · \(returned.turnLabel)", systemImage: "pin.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(Theme.primaryText)
    }
}

#if os(iOS)
/// `pinStrip`: two or more pins in this chat, on one glass bar over the composer. The chips are
/// opaque (no glass on glass); any of them, or Open Pins, opens the Pins sheet.
private struct PinStrip: View {
    let host: WidgetHost
    let openPins: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let pins = host.chatPins
        if pins.count >= 2, typeSize.isAccessibilitySize {
            // At accessibility sizes the chips would truncate to initials and the strip would
            // cover half the chat, so it folds into one full-width button; the sheet lists them.
            Button(action: openPins) {
                Label("Open Pins · \(pins.count)", systemImage: "pin.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        } else if pins.count >= 2 {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Label("Pinned in this chat · \(pins.count)", systemImage: "pin.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    Button("Open Pins", action: openPins)
                        .buttonStyle(WidgetActionButtonStyle(role: .secondary, fillsWidth: false))
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(pins) { ref in
                            PinStripChip(host: host, ref: ref, action: openPins)
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
            .padding(12)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
    }
}

private struct PinStripChip: View {
    let host: WidgetHost
    let ref: PinnedWidgetRef
    let action: () -> Void

    var body: some View {
        let current = host.current(ref)
        let state = host.state(of: current.ref)
        let payload = state?.showsLiveContent == true ? host.store.payload(ref.widgetID) : nil
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(state.map { current.ref.displayTitle(for: $0) } ?? ref.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Text("· \(current.label)")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                    if let state {
                        Text(state.compactStatusText)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint(state))
                    }
                }
                .lineLimit(1)
                Text(detail(payload: payload))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            .frame(maxWidth: 220, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens Pins")
        .task(id: ref.widgetID) { if state == nil { host.load(ref) } }
    }

    private func tint(_ state: PinnedWidgetState) -> Color {
        switch state.tone {
        case .live: Theme.success
        case .updated: Theme.info
        case .caution: Theme.caution
        case .neutral: Theme.secondaryText
        }
    }

    /// "8,796 avg · rev 2": the value as it reads now; nothing of a private or gone widget.
    private func detail(payload: WidgetPayload?) -> String {
        let revision = String(localized: "rev \(ref.latestRevision ?? ref.savedRevision)")
        guard let payload, !payload.isPrivate else { return revision }
        let value = payload.envelope.summary ?? payload.envelope.fallbackText
        return "\(value) · \(revision)"
    }
}
#endif

/// A transcript row, as proposed, with its edges its own frame's. The transcript's stack lines its
/// rows up by their leading edge and asks each where that is; a row answers by asking its own
/// stacks all the way down, measuring their text, on every layout pass. Rows that grew in had
/// `HeightFraction` to stop that, but the reply being written fades in instead, so each redraw of
/// it had the stack measure the whole reply again.
///
/// A row can be more than one view: the last row of a call whose Transcript is open is followed
/// by the call's card. They stack top to bottom, `spacing` apart, as the transcript's rows do.
/// Only the first was placed before, so the card was drawn over the middle of the reply.
///
/// A row with no views (one of a call's turns, folded into its card) claims minus one gap. The
/// stack still puts its gap beside an empty row, so each folded turn left a blank 30 points
/// above the card; this takes that back wherever the row sits.
private nonisolated struct RowEdges: Layout {
    var spacing: CGFloat

    /// Several views' sizes as `sizeThatFits` measured them, by the width they were given, so
    /// placing them doesn't measure the reply again. One view is measured only for its size.
    typealias Cache = LayoutMemo<CGFloat?, [CGSize]>

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.removeAll()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let first = subviews.first else { return CGSize(width: 0, height: -spacing) }
        guard subviews.count > 1 else { return first.sizeThatFits(proposal) }
        let sizes = cache.keep(subviews.map { $0.sizeThatFits(Self.stacked(proposal)) }, for: proposal.width)
        let height = sizes.reduce(0) { $0 + $1.height } + spacing * CGFloat(sizes.count - 1)
        return CGSize(width: sizes.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard subviews.count > 1 else {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
            return
        }
        let stacked = Self.stacked(proposal)
        let measured = cache.kept(for: proposal.width).flatMap { $0.count == subviews.count ? $0 : nil }
        var top = bounds.minY
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: bounds.minX, y: top), anchor: .topLeading, proposal: stacked)
            top += (measured?[index] ?? subview.sizeThatFits(stacked)).height + spacing
        }
    }

    /// Each of several views gets the row's width and as much height as it needs.
    private static func stacked(_ proposal: ProposedViewSize) -> ProposedViewSize {
        ProposedViewSize(width: proposal.width, height: nil)
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGFloat? {
        nil
    }
}

/// Lays its content out as proposed and claims only `fraction` of its height (the content draws
/// past it, top-aligned). The proposal passes through untouched: at full height it changes
/// nothing, so the lazy stack measures rows exactly as without it.
private nonisolated struct HeightFraction: Layout {
    var fraction: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(proposal)
        guard fraction < 1 else { return size }
        return CGSize(width: size.width, height: size.height * max(fraction, 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        guard fraction < 1 else {
            child.place(at: bounds.origin, anchor: .topLeading, proposal: proposal)
            return
        }
        let size = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: proposal.height))
        child.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: size.height))
    }

    // Every row keeps this layout (a transition's identity stays applied), and the default
    // alignment answer asks the whole row again: the transcript's stack, aligning its rows, walked
    // every row's contents on each layout pass. A row's edges are its own frame's.
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? {
        nil
    }
}

/// A turn as VoiceOver hears it (`docs/chat.md` §4a).
enum ReplyPhase: Equatable {
    case idle, thinking, replying

    static func announcement(from old: Self, to new: Self, name: String) -> String? {
        switch (old, new) {
        case (.idle, .thinking): String(localized: "\(name) is thinking")
        case (_, .replying) where old != .replying: String(localized: "Replying")
        case (.thinking, .idle), (.replying, .idle): String(localized: "Reply finished")
        default: nil
        }
    }
}

/// The chat's scroll view as the platform draws it, so a page of earlier messages going in above
/// the screen moves it in the same pass (`docs/chat.md` §4). Neither the size-change anchor nor a
/// scroll position held there: the screen showed other rows for a frame, a page's height away.
@MainActor
final class ScrollHold {
    #if os(iOS)
    fileprivate weak var view: UIScrollView?
    func stopGlide() {}
    #else
    fileprivate weak var view: NSScrollView?
    private var glideLink: CADisplayLink?
    private var glideProxy: GlideTickProxy?
    private var glideStart: CFTimeInterval?
    private var glideWaitTicks = 0
    private var glideDuration: CFTimeInterval = 0
    private var glideFromOffset: CGFloat = 0
    private var glideToOffset: CGFloat = 0
    private var glideCompletion: (() -> Void)?

    /// Smoothly glides the transcript's `NSScrollView` to `targetTop` (`anchorTop - landingGap`,
    /// measured from content top below the top bar) on a display link using the exact cubic Bezier
    /// curve `(0.32, 0, 0.12, 1)`. Stepping `NSClipView` directly avoids driving SwiftUI's
    /// `ScrollPosition` animation clock through `AttributeGraph` on every display frame.
    func glide(to targetTop: CGFloat, duration: CFTimeInterval, onComplete: @escaping () -> Void) -> Bool {
        stopGlide()
        guard let view, view.window != nil, duration > 0 else { return false }
        let proxy = GlideTickProxy { [weak self] link in
            self?.tickGlide(link)
        }
        let link = view.displayLink(target: proxy, selector: #selector(GlideTickProxy.tick(_:)))
        glideProxy = proxy
        glideLink = link
        glideStart = nil
        glideWaitTicks = 0
        glideDuration = duration
        // Store the requested `targetTop` here and resolve both start/end offsets on the first
        // display tick, after AppKit has updated `documentView.frame.height` with the new runway.
        glideFromOffset = 0
        glideToOffset = targetTop
        glideCompletion = onComplete
        link.add(to: .main, forMode: .common)
        return true
    }

    func stopGlide() {
        glideLink?.invalidate()
        glideLink = nil
        glideProxy = nil
        glideStart = nil
        glideWaitTicks = 0
        glideCompletion = nil
    }

    private func tickGlide(_ link: CADisplayLink) {
        guard let view else { return stopGlide() }
        // Capture start time and post-layout scroll bounds on the first display tick after commit
        // so the send frame's layout cost never eats into the glide curve and `documentView`
        // already includes the runway height.
        let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
        let start: CFTimeInterval
        if let existing = glideStart {
            start = existing
        } else {
            let clip = view.contentView
            let contentHeight = view.documentView?.frame.height ?? 0
            let topInset = view.contentInsets.top
            let bottomInset = view.contentInsets.bottom
            let isFlipped = view.documentView?.isFlipped ?? true
            let currentOffset = isFlipped ? clip.bounds.minY : (contentHeight - clip.bounds.maxY)
            let desiredOffset = CGFloat(SendGlideMath.targetContentOffset(
                targetTop: Double(glideToOffset),
                topInset: Double(topInset),
                bottomInset: Double(bottomInset),
                contentHeight: Double(contentHeight),
                clipHeight: Double(clip.bounds.height)
            ))
            // `NextFrame.run` on macOS dispatches on the next main turn, so tick 0 can arrive
            // before AppKit commits the new runway height to `documentView.frame.height`. If the
            // target still clamps short of `glideToOffset - topInset`, wait a few display ticks
            // for AppKit's layout pass before concluding the chat is genuinely short.
            let unclamped = max(-topInset, glideToOffset - topInset)
            if desiredOffset < unclamped - 1, glideWaitTicks < 8 {
                glideWaitTicks += 1
                return
            }
            guard abs(desiredOffset - currentOffset) > 0.5 else {
                applyOffset(desiredOffset, in: view)
                let done = glideCompletion
                stopGlide()
                done?()
                return
            }
            glideFromOffset = currentOffset
            glideToOffset = desiredOffset
            glideStart = now
            return
        }
        let elapsed = max(0, now - start)
        let t = min(1, elapsed / glideDuration)
        let eased = SendGlideMath.timingCurve(t)
        let offset = glideFromOffset + (glideToOffset - glideFromOffset) * CGFloat(eased)
        applyOffset(offset, in: view)
        if t >= 1 {
            let done = glideCompletion
            stopGlide()
            done?()
        }
    }

    private func applyOffset(_ offset: CGFloat, in view: NSScrollView) {
        let clip = view.contentView
        let contentHeight = view.documentView?.frame.height ?? 0
        let isFlipped = view.documentView?.isFlipped ?? true
        let originY = CGFloat(SendGlideMath.clipOriginY(
            contentOffset: Double(offset),
            contentHeight: Double(contentHeight),
            clipHeight: Double(clip.bounds.height),
            isFlipped: isFlipped
        ))
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: originY))
        view.reflectScrolledClipView(clip)
    }

    private final class GlideTickProxy: NSObject {
        let onTick: @MainActor (CADisplayLink) -> Void

        init(_ onTick: @escaping @MainActor (CADisplayLink) -> Void) {
            self.onTick = onTick
        }

        @objc func tick(_ link: CADisplayLink) {
            MainActor.assumeIsolated { onTick(link) }
        }
    }
    #endif

    /// Moves what's shown down the content by `delta`, as the rows above it grew by that much.
    func shift(by delta: CGFloat) {
        guard let view, abs(delta) > 0.25 else { return }
        #if os(iOS)
        view.contentOffset.y += delta
        #else
        let clip = view.contentView
        var origin = clip.bounds.origin
        origin.y += view.documentView?.isFlipped == false ? -delta : delta
        clip.scroll(to: origin)
        view.reflectScrolledClipView(clip)
        #endif
    }
}

/// Finds the scroll view it sits in for `hold`.
private struct ScrollHoldFinder {
    let hold: ScrollHold
}

#if os(iOS)
extension ScrollHoldFinder: UIViewRepresentable {
    func makeUIView(context: Context) -> FinderView {
        let view = FinderView()
        view.hold = hold
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: FinderView, context: Context) {}

    final class FinderView: UIView {
        weak var hold: ScrollHold?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            var next = superview
            while let view = next, !(view is UIScrollView) { next = view.superview }
            hold?.view = next as? UIScrollView
        }
    }
}
#else
extension ScrollHoldFinder: NSViewRepresentable {
    func makeNSView(context: Context) -> FinderView {
        let view = FinderView()
        view.hold = hold
        return view
    }

    func updateNSView(_ view: FinderView, context: Context) {}

    final class FinderView: NSView {
        weak var hold: ScrollHold?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            hold?.view = enclosingScrollView
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

#if DEBUG
/// Observes only the active live turn when `-HERMES_FRAME_LOG YES` is on, emitting anonymous
/// `send.firstWork` and `send.firstProse` milestones and reporting the live row's frame for
/// bottom-follow measurement without reading live words in `TranscriptView.body` or modifying any
/// row's view hierarchy when frame logging is off.
private struct SendLiveProbe: View {
    let conversation: ConversationModel
    let turnID: String
    let edge: TranscriptView.EdgeTracker
    let onMeasure: (CGRect) -> Void

    var body: some View {
        let turn = conversation.liveTurn
        let hasWork = turn.map {
            $0.id == turnID && (
                !$0.steps.isEmpty || !$0.plan.isEmpty || $0.models != nil
                    || $0.state == .waitingForApproval || conversation.live?.status != nil
            )
        } ?? false
        let hasProse = turn.map { $0.id == turnID && !$0.answer.isEmpty } ?? false
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(TranscriptView.contentSpace)) } action: { frame in
                onMeasure(frame)
            }
            .onChange(of: hasWork, initial: true) { _, arrived in
                if arrived { edge.recordFirstWork(for: turnID) }
            }
            .onChange(of: hasProse, initial: true) { _, arrived in
                if arrived { edge.recordFirstProse(for: turnID) }
            }
    }
}
#endif

#if os(macOS)
/// Esc clears the source outline from anywhere in the window (`docs/widgets.md` §4.1). An
/// approval's Deny, or a panel over the chat, keeps Esc while it shows.
private struct SourceReturnEscape: View {
    let conversation: ConversationModel
    let panelOverChat: Bool

    var body: some View {
        if conversation.shownInspector?.sourceReturn != nil, conversation.pendingApproval == nil, !panelOverChat {
            Button("Clear Highlight") { conversation.shownInspector?.clearSourceReturn() }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }
}
#endif
