import HermesKit
import HermesPush
import SwiftUI
import UniformTypeIdentifiers

/// One conversation: transcript, composer, and the toolbar with the model picker.
struct ChatScreen: View, Equatable {
    @Bindable var conversation: ConversationModel
    let workspace: BotWorkspace
    /// False while the Mac keeps the screen warm behind another route (Bots, Tasks, Skills): its
    /// toolbar and Inspector step out and the chat counts as off screen (`docs/chat.md` §3c).
    /// Always true on iPhone and iPad, where a route change replaces the screen.
    var isActive = true

    /// The screen compares by the chat, gateway and route it's given (`.equatable()` where it's
    /// placed), so the window redrawing above it doesn't redraw the chat: SwiftUI's own comparison
    /// never held, and each pass over the window redrew the screen and its composer
    /// (`docs/chat.md` §3c). What the chat shows still redraws it, read from the models.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.conversation === rhs.conversation && lhs.workspace === rhs.workspace && lhs.isActive == rhs.isActive
    }

    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage(PreferenceKey.haptics) private var hapticsEnabled = true
    @State private var composerFocused = false
    @State private var hasHelperBar = false
    /// The iPad's review desk covers the chat (full screen), which then shows the call pill itself.
    @State private var deskCoversChat = false
    /// Scoped Model & Effort popover above the bottom composer anchor (`docs/polish-wave1.md` §1A).
    @State private var showsModelPopover = false
    /// The bottom bar's glass: the approval card and error banner grow out of the composer's.
    @Namespace private var bottomGlass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A Mac window under 700 pt: the Bot's toolbar drops Routines, still in its ··· menu
    /// (`docs/chat.md` §4).
    @Environment(\.windowIsNarrow) private var windowIsNarrow
    /// The sidebar is over the chat: the centered title steps aside so it never draws on the glass.
    @Environment(\.sidebarShowsOverChat) private var sidebarShowsOverChat
    /// The centred composer's lift and where the top bar ends, read only by the bar that uses
    /// them (`ChatMetrics`).
    @State private var metrics = ChatMetrics()
    /// The heights the lift is worked out from, kept out of the view's state so measuring them
    /// redraws nothing.
    @State private var heights = ChatHeights()
    @State private var showsPermissions = false
    /// Measured `CodeBox` overflow of the docked `ApprovalCard` (keyed by approval id so a stale
    /// measurement or out-of-order appear/disappear can never carry across requests).
    @State private var dockedCommandOverflows: (id: String, overflows: Bool)?
    /// Measured `.global` frame of the docked `ApprovalCard`'s `CodeBox`, keyed by approval id, so
    /// overlap with the floating iPad `TalkPanel` disables spoken Allow immediately.
    @State private var dockedCommandFrame: (id: String, frame: CGRect)?
    /// Per-presentation token for the currently mounted docked `ApprovalCard`.
    @State private var dockedPresentationToken = UUID()
    /// True when the docked `ApprovalCard` is covered by `panelOverChat` (narrow Inspector or
    /// sidebar overlay) or one of its own confirmation alerts (`Always Allow`, `Deny with a note`),
    /// keyed by approval id.
    @State private var dockedApprovalCovered: (id: String, covered: Bool)?
    /// The card stepped aside for the dock (`docksWhileTyping`), changed with an animation.
    @State private var docksRequest = false
    /// The card's bottom edge in the window, which stays put however tall the card is, and the
    /// card's own height, for fitting it under the top bar (`dockRoom`).
    @State private var dockBottom: CGFloat?
    @State private var dockContentHeight: CGFloat = 0
    @State private var dockScroll = ScrollPosition(edge: .bottom)
    /// The person scrolled the overflowing card themselves, so a change in its room (the keyboard,
    /// a longer message) leaves it where they put it.
    @State private var dockScrolledByPerson = false
    /// The chat with its inspector, for choosing where the Team opens.
    @State private var screenSize: CGSize = .zero
    #if os(iOS)
    /// The chat's exact size, kept out of the view's state so measuring it redraws nothing.
    @State private var measured = MeasuredSize()
    #endif
    #if os(iOS)
    /// Whether the chat's bar runs down the side, on the iPhone Duo (`docs/chat.md` §4).
    @State private var barIsVertical = false
    /// The window's width, measured around the split view's columns; 0 outside a window's root.
    /// Not on the Mac, which never uses it here: reading it redrew the chat at launch.
    @Environment(\.windowWidth) private var windowWidth
    @Environment(\.windowHeight) private var windowHeight
    #endif
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Where the Bot's open cards are laid, read only while they're open (`BotCardsFrames`).
    @State private var cardsFrames = BotCardsFrames()
    /// False while the keyboard leaves no height for the cards pill (`docs/composer.md` §1).
    @State private var cardsPillFits = true
    /// Block-scoped quote & list copy overlay and quiet zero-reflow receipt (`docs/chat.md` §3).
    @State private var blockCopy = BlockCopyCoordinator()

    private var isMac: Bool {
        #if os(macOS)
        true
        #else
        false
        #endif
    }

    private var isPad: Bool {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad
        #else
        false
        #endif
    }

    private var isWide: Bool {
        #if os(macOS)
        true
        #else
        horizontalSizeClass == .regular
        #endif
    }

    /// The Inspector sits beside the chat on the Mac, and on iPad and the iPhone Duo's inner
    /// display where the window is wider than tall; elsewhere it opens as a sheet. The window's
    /// size decides, never the device (`docs/inspector.md` §1, `WindowLayout.inspectorPlacement`),
    /// and never the chat's own width: the sidebar steps aside while the column shows, so a chat
    /// beside the sidebar (661 pt on the Duo's inner display) still gets the column.
    private var usesInspectorPanel: Bool {
        #if os(macOS)
        // Behind another route the column closes; the Mac has no sheet for it to fall back to.
        isActive
        #else
        WindowLayout.inspectorPlacement(
            width: windowWidth > 0 ? windowWidth : screenSize.width,
            // The window's, never the chat's: the keyboard shortens the chat (`MainView`).
            height: windowHeight > 0 ? windowHeight : screenSize.height,
            isRegularWidth: horizontalSizeClass == .regular,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        ) == .column
        #endif
    }

    /// The Team opens in the Inspector's Team tab; on iPhone a helper still pushes its own page.
    private var helperNavigator: HelperNavigator {
        let conversation = conversation
        let helpersInInspector = isWide
        // The Inspector is asked for only when a helper opens, so drawing the chat never makes one.
        return HelperNavigator(
            chat: ObjectIdentifier(conversation),
            opensInInspector: helpersInInspector,
            openTeam: { id in
                conversation.helpers.closePushedHelper()
                conversation.helpers.shownHelper = nil
                conversation.inspector.openTeam(id)
            },
            openHelper: { helperID, teamID in
                // An approval that waits is never covered by a helper's thread.
                let surface: HelperThreadSurface = usesInspectorPanel ? .sidePanel
                    : (helpersInInspector ? .inspectorSheet : .pushedPage)
                guard HelperThreadVisibility(surface: surface, approvalWaits: !conversation.approvalQueue.isEmpty).opens else { return }
                if helpersInInspector {
                    conversation.helpers.shownHelper = helperID
                    conversation.inspector.openTeam(teamID)
                } else {
                    // A box that held focus is still UIKit's first responder, and UIKit gives it
                    // focus back as the page pops, under the sliding page, which leaves the box
                    // behind the keyboard; let it go before the push, so Follow up (or a plain
                    // Back) brings focus back only once the page has gone (ComposerFocusRequest).
                    Keyboard.dismiss()
                    conversation.helpers.pushedHelper = helperID
                }
            }
        )
    }

    /// Set when this is a Bot's Bot Chat.
    private var roster: BotRoster? {
        conversation.isBotChat ? workspace.roster : nil
    }

    /// A new chat in a project shows the project's own suggestions above the composer.
    private var startsInProject: Bool {
        conversation.sessionID == nil && !conversation.isBotChat && workspace.projects.isAvailable
            && (conversation.placement ?? workspace.projects.defaultPlacement).projectID != nil
    }

    /// Wide layouts centre the composer on an empty chat, like Grok on the web and Mac.
    private var centersComposer: Bool {
        isWide && conversation.isKnownEmpty
    }

    var body: some View {
        #if DEBUG
        let _ = LaunchTrace.body("ChatScreen") { Self._printChanges() }
        #endif
        ZStack {
            Theme.canvas.ignoresSafeArea()
            CeilingMarker(read: { [metrics] in metrics.ceiling }, write: { [metrics] in metrics.ceiling = $0 })
                // Here rather than on the screen's long modifier chain, which is at the type
                // checker's limit.
                .modifier(ComposerFocusRequest(workspace: workspace, conversation: conversation, isActive: isActive, focused: $composerFocused))
            // The screen stays as chats change (switching is a data change, not a rebuild of
            // the toolbar and composer); the chat's own content is its own for each one, and the
            // last few stay built behind it so going back is instant (`docs/chat.md` §3c).
            WarmChatStack(
                conversation: conversation,
                workspace: workspace,
                capacity: WarmPool<ObjectIdentifier>.capacity(isMac: isMac, isPad: isPad, isRegularWidth: horizontalSizeClass == .regular),
                isWide: isWide,
                composerFocused: $composerFocused
            )
            .environment(\.blockCopy, blockCopy)
            // Behind another route the Bot's cards stop being read, as when the chat closes.
            if let botCards, isActive {
                BotCardsLifetime(model: botCards)
                    .id(botCards.profile)
            }
            // The open cards (or bottom Model & Effort popover) close on a tap or scroll in the chat.
            if botCardsPanelIsOpen || showsModelPopover {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        botCards?.setOpen(false)
                        showsModelPopover = false
                    }
                    .simultaneousGesture(DragGesture(minimumDistance: 6).onChanged { _ in
                        botCards?.setOpen(false)
                        showsModelPopover = false
                    })
                    .accessibilityHidden(true)
                if botCardsPanelIsOpen {
                    // Typing closes Bot cards too. Only while they're open: watching the draft from the
                    // screen itself redrew the whole chat on every keystroke (`docs/chat.md` §3c).
                    DraftWatcher(conversation: conversation) { botCards?.setOpen(false) }
                }
            }
        }
        // The Mac never opens the cards' panel (`BotCardsPlacement`), so it skips the global
        // frames the panel is placed by: each changed on every frame of a sidebar or Inspector
        // animation and redrew the whole screen (`docs/chat.md` §3c).
        #if !os(macOS)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardsFrames.chatLayer = $0 }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3), value: botCardsPanelIsOpen)
        #endif
        // Whole points: a fraction from an animating column is no reason to redraw.
        .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { heights.content = $0; refitLift() }
        // Clear of the iPhone Duo's fold: in book the composer moves into one half, in tabletop
        // it stays below the fold (`docs/chat.md` §5).
        .modifier(ChatBottomBar(metrics: metrics, bar:
            bottomBar
                .padding(.trailing, talkPanelTrailingClearance)
                .modifier(HiddenUnderDesk())
                .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { heights.bar = $0; refitLift() }
                #if !os(macOS)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY.rounded() } action: { cardsFrames.barTop = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY.rounded() } action: { cardsFrames.barBottom = $0; refitCardsPill() }
                #endif
        ))
        .safeAreaBar(edge: .top) {
            VStack(spacing: 8) {
                // The access gateway turns Bot Mode away too, and Retry can't get past it: a Bot
                // chat offers the sign-in like any chat (`chatAccessExpired`, §11.10).
                if let roster, workspace.accessRefusal == nil {
                    BotModeBanner(roster: roster)
                } else {
                    ConnectionBanner(workspace: workspace)
                }
                // The Bot's cards: a pill under the toolbar where the toolbar has no room for them.
                if let botCards, botCards.isShown, cardsPillFits, case .bar(let groups, let opensPanel, let isLarge) = botCardsPlacement {
                    BotCardsPill(model: botCards, groups: groups, opensPanel: opensPanel, isLarge: isLarge) { cardsFrames.pill = $0 }
                        .padding(.top, 8)
                        .padding(.horizontal, isLarge ? (isWide ? 20 : 10) : 0)
                        .frame(maxWidth: isLarge ? Theme.readableWidth + 40 : nil)
                        .zIndex(1)
                        .transition(.opacity)
                }
                // The archive under way (`startFreshToast`, `docs/bots-groups-skills.md` §1.5).
                if let roster, let name = conversation.botName, roster.isStartingFresh(name) {
                    StartFreshToast()
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                // ⌘F: find in the loaded chat (`docs/search.md` §2).
                if conversation.findText != nil {
                    FindInChatBar(conversation: conversation)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.2), value: conversation.findText == nil)
            .animation(.snappy(duration: 0.2), value: conversation.botName.map { roster?.isStartingFresh($0) == true } == true)
            .animation(.easeOut(duration: 0.2), value: botCards?.isShown == true)
            #if !os(macOS)
            // Its top edge stays put when the pill comes and goes, so hiding the pill can't bring it back.
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY.rounded() } action: { cardsFrames.topBar = $0; refitCardsPill() }
            #endif
            .modifier(HiddenUnderDesk())
        }
        // The panel lies over the chat and never sizes it: a list taller than the room would
        // push the composer down, which would give the list more room. It lies over the bars
        // too, not in the content under them: the top bar draws its edge effect for a scroll
        // view below it, which with Increase Contrast was a grey band above the open list.
        #if !os(macOS)
        .overlay { botCardsLayer }
        .overlay { BlockCopyOverlay(coordinator: blockCopy, bottomBarHeight: heights.bar) }
        #endif
        .onChange(of: conversation.stableKey) { _, _ in blockCopy.dismiss() }
        .onChange(of: composerFocused) { _, focused in
            if focused { closeBotCardsPanel() }
            #if !os(macOS)
            refitCardsPill()
            #endif
        }
        #if os(macOS)
        .modifier(ChatToolbar(isActive: isActive, items: toolbar))
        #endif
        .environment(\.helperNavigator, helperNavigator)
        .environment(\.chatInspector, ChatInspector(conversation: conversation))
        .modifier(HelperPresentation(conversation: conversation, workspace: workspace, navigator: helperNavigator,
                                     usesPanel: usesInspectorPanel))
        #if os(macOS)
        // The Inspector makes the chat a split view column, sized by AppKit from the chat's
        // minimum. A question card counts at its narrowest, picks as tall as their text, so with
        // one up that minimum passed the window's height: the chat was laid out taller than its
        // window, and while the window wasn't on screen AppKit kept re-solving it until it threw
        // (`docs/development.md`). The chat takes the room it's given.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        #endif
        #if os(iOS)
        // The call minimised (`talkMinimised`): its pill at the top of the chat. The Mac shows it
        // over every page of the chats window instead (`CallPillHost`). Inside the inspector's
        // column, so a docked review desk keeps its bar clear; a full-screen desk shows the pill
        // above its own bar instead (`docs/inspector.md` §1a).
        .safeAreaInset(edge: .top, spacing: 0) { if !deskCoversChat { CallPillSlot() } }
        #endif
        // The Inspector: tabs for what the chat shows, beside it or in a sheet.
        .modifier(InspectorPresentation(
            conversation: conversation, workspace: workspace, usesPanel: usesInspectorPanel,
            composerFocused: $composerFocused, deskCoversChat: $deskCoversChat
        ))
        #if os(iOS)
        // Outside the inspector column: inside it, iPad drops the chat's toolbar (model picker,
        // New Chat) even while the inspector is closed.
        .modifier(ChatToolbar(isActive: true, items: toolbar))
        .readsVerticalBar($barIsVertical)
        #endif
        // Review, Undo, the timeline and the off state (`docs/checkpoints.md`).
        .modifier(CheckpointSheets(model: conversation.checkpoints))
        .modifier(ChatInspectorHooks(conversation: conversation, usesPanel: usesInspectorPanel))
        .modifier(ChatAlerts(conversation: conversation, roster: roster))
        #if os(macOS)
        // The Mac reads the chat's size only at the cards' breakpoints (`BotCardsPlacement`), so
        // it keeps just those: the exact size changed on every frame of a sidebar or Inspector
        // animation (`docs/chat.md` §3c).
        .onGeometryChange(for: CGFloat.self) {
            LayoutBucket.breakpoint($0.size.width, among: [824, 948])
        } action: { screenSize = CGSize(width: $0, height: 0) }
        #else
        // The chat reads its size against the cards' breakpoints, the window's cutoff and whether
        // the window is wider than the chat is tall, so it moves in 16 pt steps but at once across
        // any of them: every point of a resize or a keyboard's slide redrew the whole chat.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            measured.size = size
            showSize(size)
        }
        .onChange(of: windowWidth) { showSize(measured.size) }
        #endif
        #if os(macOS)
        // Behind another route the chat sets no title at all, so the window shows that route's:
        // an empty title from here still won over it. The title rides on a view that exists
        // only while the chat is shown, so the screen itself keeps its identity.
        .background {
            if isActive {
                Color.clear
                    .navigationTitle(navigationTitle)
                    .toolbarTitleDisplayMode(.inline)
            }
        }
        #else
        .navigationTitle(navigationTitle)
        .toolbarTitleDisplayMode(.inline)
        #endif
        .keepsTopBarShown()
        // First send in an empty chat on iPad and Mac: the centred composer glides to the bottom.
        .onChange(of: centersComposer) {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.42, extraBounce: 0.04)) {
                updateLift()
            }
        }
        .modifier(ChatHaptics(conversation: conversation, enabled: hapticsEnabled))
        .onChange(of: docksWhileTyping) { _, docks in
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : Theme.cardMotion) { docksRequest = docks }
        }
        // Something new to answer over an empty composer: the keyboard steps aside for its card.
        // Mid-typing it docks, and the typing carries on (`docs/quick-actions.md` §1).
        .onChange(of: conversation.waitingItems.map(\.id)) { old, new in
            guard new.contains(where: { !old.contains($0) }) else { return }
            let draftIsEmpty = conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && conversation.attachments.isEmpty && conversation.files.isEmpty
            if RequestDock.keyboardStepsAside(forArrivalWith: composerFocused, draftIsEmpty: draftIsEmpty, isWide: isWide) {
                composerFocused = false
            }
        }
        .onChange(of: conversation.id) {
            // Another chat in the same screen: nothing of the last one's carries over.
            composerFocused = false
            showsModelPopover = false
            showsPermissions = false
        }
        // A screen kept warm behind another route gives up the keyboard to it.
        .onChange(of: isActive) { _, active in
            if !active {
                composerFocused = false
                showsModelPopover = false
            }
        }
        .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
            // Every drop is taken, and what this chat can't send is said in the composer's
            // "Can't Attach" alert, never refused silently (`docs/errors.md` §10.1).
            AttachmentLoader.load(providers, into: conversation)
            return true
        }
        #if DEBUG
        // `-HERMES_OPEN_VOICE YES` starts Talk in the first chat that opens, once per launch
        // (`LaunchFlags`): opening another chat after the call doesn't start one again.
        .task {
            guard UserDefaults.standard.bool(forKey: "HERMES_OPEN_VOICE"), !TalkCenter.shared.isActive else {
                return
            }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, LaunchFlags.takeSwitch("HERMES_OPEN_VOICE") else { return }
            startTalk()
        }
        #endif
        // ⌥⌘V (Chat → Talk): start a call here; the menu ends one.
        // Counted per gateway: another gateway's count is no press.
        .onChange(of: GatewayCount(gateway: workspace.id, count: workspace.voiceToggleRequests)) { old, new in
            if isActive, old.gateway == new.gateway { startTalk() }
        }
        // Type, in the call: the cursor goes to this chat's field.
        .onChange(of: TalkCenter.shared.typeRequests) {
            guard TalkCenter.shared.session?.conversation === conversation else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                composerFocused = true
            }
        }
        #if os(iOS)
        .animation(.snappy(duration: 0.25), value: TalkCenter.shared.isExpanded)
        #endif
        // One task per chat and route, so a switch starts and cancels one task rather than three.
        // It loads the chat. While this chat is on screen its Inspector keeps its previews;
        // switching away or leaving cancels the task, and they're let go a while later. Another
        // route over a warm screen (Mac) counts as leaving: its polling stops until the chat is back.
        .task(id: "\(conversation.id)-\(isActive)") {
            conversation.loadIfNeeded()
            guard isActive else { return }
            let shown = conversation
            shown.inspectorIfLoaded?.chatOnScreen()
            // While it shows, its background processes are looked at every 5 s (`docs/background-processes.md`
            // §1) and a turn going on elsewhere every 10 s.
            shown.screenChanged(shown: true)
            // Talk asked for before this chat was on screen (a project home's composer) starts here.
            if workspace.voiceModeRequested {
                workspace.voiceModeRequested = false
                try? await Task.sleep(for: .milliseconds(350))
                startTalk()
            }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            shown.screenChanged(shown: false)
            shown.inspectorIfLoaded?.chatLeftScreen()
        }
        // Whether the Bot's ··· menu offers Open Screen: asked once the chat has stayed on screen
        // a moment with Bot Mode up (`docs/inspector.md` §2.6), so flicking through chats asks
        // nothing and makes no Inspector; starts and stops elsewhere arrive as `display.status`.
        .task(id: screenStatusTaskID) {
            guard asksScreenStatus else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            await conversation.refreshScreenStatus()
        }
    }

    // MARK: Requests

    /// While typing on a phone, the card steps aside for the dock.
    private var docksWhileTyping: Bool {
        RequestDock.docks(composerFocused: composerFocused, isWide: isWide)
    }

    /// The room above the rest of the bar, up to the top bar. On a turned phone a long card was
    /// taller than that and pushed the composer off the screen, so past it the card scrolls
    /// (`docs/quick-actions.md` §1).
    private var dockRoom: CGFloat {
        RequestDock.room(ceiling: metrics.ceiling, dockBottom: dockBottom)
    }

    private var dockOverflows: Bool { dockContentHeight > dockRoom + 1 }

    /// The card in a scroll view that is as tall as the card while it fits. It is always there,
    /// so turning the phone keeps the card's state; it scrolls and clips only past `dockRoom`,
    /// with the answers kept in view just above the composer. The card's glass has its own
    /// container inside the scroll view: the bar's container draws its glass above any clip, so
    /// a card in it ran on under the top bar.
    private var fittedRequestDock: some View {
        ScrollView(.vertical) {
            GlassEffectContainer(spacing: 10) {
                requestDock
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { dockContentHeight = $0 }
        }
        .modifier(HugsContent(maxHeight: dockRoom, fitsOffer: true))
        .scrollPosition($dockScroll)
        .defaultScrollAnchor(.bottom)
        // A card that only starts to overflow when the phone turns kept its top in view on iOS 27,
        // with the answers below the edge, so it moves to them when it appears, starts to
        // overflow or turns, and when its room changes until the person scrolls it themselves.
        .onAppear { showDockAnswers() }
        .onChange(of: dockOverflows) { showDockAnswers() }
        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { _ in showDockAnswers() }
        .onChange(of: dockRoom) {
            if !dockScrolledByPerson { dockScroll.scrollTo(edge: .bottom) }
        }
        .onScrollPhaseChange { _, phase in
            if phase == .tracking || phase == .interacting { dockScrolledByPerson = true }
        }
        .scrollDisabled(!dockOverflows)
        .scrollClipDisabled(!dockOverflows)
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectHidden()
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY.rounded() } action: { dockBottom = $0 }
    }

    private func showDockAnswers() {
        dockScrolledByPerson = false
        dockScroll.scrollTo(edge: .bottom)
    }

    /// Trailing clearance reserved for the floating iPad `TalkPanel` when an approval card is
    /// docked, shifting the card cleanly left of the panel whenever the chat column is wide enough
    /// so wide multiline commands never sit underneath the call panel (`docs/voice.md` §4.1a).
    private var talkPanelTrailingClearance: CGFloat {
        #if os(iOS)
        guard conversation.pendingApproval != nil,
              TalkCenter.shared.usesPanelPresentation,
              TalkCenter.shared.isExpanded,
              let panelFrame = TalkCenter.shared.panelFrameInGlobal,
              !panelFrame.isEmpty else { return 0 }
        let chatLayer = cardsFrames.chatLayer
        guard !chatLayer.isEmpty else { return 0 }
        let needed = max(0, chatLayer.maxX - (panelFrame.minX - 16))
        guard needed > 0, chatLayer.width - needed >= 420 else { return 0 }
        return needed
        #else
        0
        #endif
    }

    /// True when any Inspector sheet/overlay, permissions sheet, sidebar overlay, floating iPad
    /// `TalkPanel` intersecting `CodeBox`, chat alert or `ApprovalCard` confirmation dialog
    /// obscures the docked approval card (`docs/voice.md` §4.1a).
    private func dockedIsCovered(for approvalID: String) -> Bool {
        let inspectorSheetOrChanges: Bool = {
            guard let inspector = conversation.shownInspector else { return false }
            if inspector.changesSheet != nil { return true }
            return inspector.isPresented && !usesInspectorPanel
        }()
        let panelIntersectsCommand: Bool = {
            guard TalkCenter.shared.usesPanelPresentation,
                  TalkCenter.shared.isExpanded,
                  let panelFrame = TalkCenter.shared.panelFrameInGlobal,
                  !panelFrame.isEmpty else { return false }
            // Fail closed until `CodeBox` reports its `.global` frame.
            guard let measured = dockedCommandFrame, measured.id == approvalID, !measured.frame.isEmpty else {
                return true
            }
            // When the spoken-answer chip is hidden, include its height margin so hiding the chip
            // cannot shrink `TalkPanel` clear of `CodeBox` and oscillate spoken Allow back on.
            let hintMargin: CGFloat = TalkCenter.shared.session?.liveApprovalHint == nil ? 56 : 0
            let effectivePanel = CGRect(
                x: panelFrame.minX,
                y: panelFrame.minY,
                width: panelFrame.width,
                height: panelFrame.height + hintMargin
            )
            return measured.frame.insetBy(dx: -2, dy: -2).intersects(effectivePanel)
        }()
        let cardCovered = dockedApprovalCovered?.id == approvalID ? (dockedApprovalCovered?.covered ?? false) : false
        return showsPermissions
            || sidebarShowsOverChat
            || cardCovered
            || panelIntersectsCommand
            || inspectorSheetOrChanges
            || conversation.helpers.callHelper != nil
            || router?.sheet != nil
            || conversation.modelConfirmation != nil
            || conversation.pendingRestart != nil
    }

    /// Reports the composer-docked approval card's actual visibility and clipping state to an
    /// active Talk call whenever this dock is the presented approval surface (iPad landscape, Mac,
    /// or minimized iPhone call; `docs/voice.md` §4.1a).
    private func reportDockedApprovalToTalk(_ approval: ApprovalRequest) {
        guard let talk = TalkCenter.shared.session, talk.conversation === conversation else { return }
        // When full-screen `TalkScreen` is expanded over this chat, `TalkApprovalSlot` owns
        // visibility reporting instead of the covered composer dock underneath.
        guard TalkCenter.shared.usesPanelPresentation || !TalkCenter.shared.isExpanded else { return }
        let visibleCommand = approval.command.map { VisibleText.of($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let measured = dockedCommandOverflows?.id == approval.id ? dockedCommandOverflows?.overflows : nil
        let overflows = visibleCommand.isEmpty ? true : (measured ?? true)
        let foreground = scenePhase == .active && isActive
        let needsPanelFrame = TalkCenter.shared.usesPanelPresentation
            && TalkCenter.shared.isExpanded
            && (TalkCenter.shared.panelFrameInGlobal.map { !$0.isEmpty } ?? false)
        let hasCommandFrame = dockedCommandFrame?.id == approval.id && !(dockedCommandFrame?.frame.isEmpty ?? true)
        let measurementPending = !visibleCommand.isEmpty
            && foreground
            && !(dockOverflows || docksRequest)
            && (measured == nil || (needsPanelFrame && !hasCommandFrame))
        talk.reportApprovalPresentation(
            id: approval.id,
            presentationToken: dockedPresentationToken,
            visibleCommand: visibleCommand,
            commandOverflows: overflows,
            isForegroundVisible: foreground,
            isCovered: dockedIsCovered(for: approval.id),
            isClippedByAncestor: dockOverflows || docksRequest,
            isMeasurementPending: measurementPending
        )
    }

    @ViewBuilder
    private var requestDock: some View {
        if docksRequest {
            NeedsYouDock(conversation: conversation) { composerFocused = false }
                .modifier(DockSlot(id: "dock", glass: bottomGlass))
        } else if let approval = conversation.pendingApproval {
            ApprovalCard(
                approval: approval,
                asker: askerName,
                waiting: conversation.waitingApprovals,
                onChoice: { conversation.respond(to: approval, with: $0) },
                onChoiceForAll: conversation.respondToAll,
                extras: conversation.usesGateway ? ApprovalCard.Extras(
                    explain: { conversation.deny(approval, saying: String(localized: "Explain what this command does and why you need it.")) },
                    denyWithNote: { conversation.deny(approval, saying: $0) },
                    allowEverything: {
                        // Never for a card fill or a flagged command: those are answered on their
                        // own card (an alert left up as the request changed lands here too).
                        guard !approval.isPaymentFill, !approval.smartDenied else { return }
                        conversation.setAllowsEverything(true)
                        conversation.respond(to: approval, with: .once, quietly: true)
                    },
                    showPermissions: { showsPermissions = true }
                ) : nil,
                onCommandOverflowChange: { overflows in
                    dockedCommandOverflows = (approval.id, overflows)
                    reportDockedApprovalToTalk(approval)
                },
                onCommandFrameChange: { frame in
                    dockedCommandFrame = (approval.id, frame)
                    reportDockedApprovalToTalk(approval)
                },
                onCoverChange: { covered in
                    dockedApprovalCovered = (approval.id, covered)
                    reportDockedApprovalToTalk(approval)
                }
            )
            // A new request gets a new card: no alert or Face ID prompt carries over to it.
            .id(approval.id)
            .onAppear {
                dockedPresentationToken = UUID()
                reportDockedApprovalToTalk(approval)
            }
            .onChange(of: approval) { _, next in
                dockedPresentationToken = UUID()
                reportDockedApprovalToTalk(next)
            }
            .onChange(of: scenePhase) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: isActive) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: dockedIsCovered(for: approval.id)) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: dockOverflows) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: docksRequest) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: TalkCenter.shared.isActive) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: TalkCenter.shared.isExpanded) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: TalkCenter.shared.usesPanelPresentation) { _, _ in reportDockedApprovalToTalk(approval) }
            .onChange(of: TalkCenter.shared.panelFrameInGlobal) { _, _ in reportDockedApprovalToTalk(approval) }
            .onDisappear {
                let disappearingToken = dockedPresentationToken
                if dockedCommandOverflows?.id == approval.id { dockedCommandOverflows = nil }
                if dockedCommandFrame?.id == approval.id { dockedCommandFrame = nil }
                if dockedApprovalCovered?.id == approval.id { dockedApprovalCovered = nil }
                if let talk = TalkCenter.shared.session,
                   talk.conversation === conversation,
                   TalkCenter.shared.usesPanelPresentation || !TalkCenter.shared.isExpanded {
                    talk.clearApprovalPresentation(id: approval.id, presentationToken: disappearingToken)
                }
            }
            .sheet(isPresented: $showsPermissions) {
                ChatPermissionsSheet(conversation: conversation)
            }
            .modifier(DockSlot(id: "approval", glass: bottomGlass))
        } else if let request = conversation.shownRequest {
            VStack(alignment: .trailing, spacing: 6) {
                // Several waiting: which one of how many, stepped through as in the dock.
                let requests = conversation.requests.map(WaitingItem.request)
                if requests.count > 1, let index = requests.firstIndex(where: { $0.id == "r:" + request.id }) {
                    WaitingStepper(conversation: conversation, items: requests, index: index)
                        .padding(.horizontal, 4)
                        .glassEffect(.regular, in: .capsule)
                }
                RequestCard(request: request, conversation: conversation)
                    .id(request.id)
                    .modifier(DockSlot(id: "approval", glass: bottomGlass))
            }
        }
    }

    // MARK: Talk

    /// Talk (`docs/voice.md` §4): full screen on iPhone and iPad portrait, a panel on iPad
    /// landscape, its own window on the Mac.
    private var voiceModeAction: (() -> Void)? {
        startTalk
    }

    private func startTalk() {
        composerFocused = false
        TalkCenter.shared.start(conversation: conversation, workspace: workspace)
    }

    /// Who asks for approvals here.
    private var askerName: String {
        if let roster, let name = conversation.botName { return roster.bot(named: name)?.title ?? name }
        return "Hermes"
    }

    private var navigationTitle: String {
        ChatContent.title(of: conversation, workspace: workspace)
    }

    /// How far to raise the composer so it sits a little above the middle of an empty chat,
    /// leaving room above it for the greeting.
    /// Measurements only re-fit a centred composer (window resized, keyboard shown); the glide
    /// down on the first send is `onChange(of: centersComposer)`'s, animated. Opening or resizing
    /// the scoped Model & Effort popover never refits the lift, so the bottom anchor stays pinned.
    private func refitLift() {
        if centersComposer, !showsModelPopover { updateLift() }
    }

    private func updateLift() {
        let target = centersComposer ? heights.lift(isWide: isWide) : 0
        if target != metrics.lift { metrics.lift = target }
    }

    @ViewBuilder
    private var centredChips: some View {
        if let roster, let name = conversation.botName {
            BotSuggestionChips(roster: roster, botName: name, conversation: conversation, focused: $composerFocused, centered: true)
        } else {
            ChatSuggestionChips(conversation: conversation, focused: $composerFocused, centered: true)
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if conversation.pendingApproval != nil || !conversation.requests.isEmpty {
                fittedRequestDock
                    .transition(reduceMotion ? .opacity : .risesFromComposer)
            }
            // Before the request's card: its scroll view gives way, the composer doesn't.
            ChatBarStack {
                if hasBarParts {
                    barParts
                        .transition(ComposerView.rowAppears)
                }
                GlassEffectContainer(spacing: 10) {
                    VStack(spacing: 10) {
                        ComposerView(
                            conversation: conversation,
                            workspace: workspace,
                            focused: $composerFocused,
                            onVoiceMode: voiceModeAction,
                            showsModelPopover: $showsModelPopover,
                            onPanelHeightChange: { heights.composer = $0; refitLift() }
                        )
                            .glassEffectID("composer", in: bottomGlass)
                        if centersComposer, !startsInProject {
                            centredChips
                                .padding(.top, 6)
                                .onGeometryChange(for: CGFloat.self) { ($0.size.height + 16).rounded() } action: { heights.chips = $0 }
                                .transition(ComposerView.rowAppears)
                        }
                    }
                }
            }
            .layoutPriority(1)
        }
        .frame(maxWidth: Self.bottomBarMaxWidth)
        .padding(.horizontal, isWide ? 20 : 10)
        .modifier(ComposerLift(metrics: metrics, base: isWide ? 14 : 6))
        .overlay {
            HelperBarPresence(store: conversation.helpers, isVisible: $hasHelperBar)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    /// The Inspector whose pill stands above the composer on iPhone and iPad portrait.
    private var pilledInspector: InspectorModel? {
        guard !usesInspectorPanel, let inspector = conversation.shownInspector,
              !inspector.tabs.isEmpty, !inspector.isPresented else { return nil }
        return inspector
    }

    private var hasBarParts: Bool {
        conversation.refusedNotice != nil || conversation.banner != nil || conversation.goal != nil
            || ListenPlayer.shared.isActive || pilledInspector != nil || hasHelperBar
    }

    /// What stands above the composer, scrolling where there is too little height for all of it.
    private var barParts: some View {
        ChatBarParts {
            if let notice = conversation.refusedNotice {
                ChatRefusalNotice(notice: notice, conversation: conversation)
                    .glassEffectID("refused", in: bottomGlass)
                    .transition(ComposerView.rowAppears)
            } else if let banner = conversation.banner {
                ChatProblemBanner(problem: banner, conversation: conversation)
                    .glassEffectID("banner", in: bottomGlass)
                    .transition(ComposerView.rowAppears)
            }
            if let goal = conversation.goal {
                GoalBar(goal: goal, onClear: conversation.clearGoal)
                    .glassEffectID("goal", in: bottomGlass)
                    .transition(ComposerView.rowAppears)
            }
            // A reply being read aloud, from this chat or another (`miniPlayer`): 12 pt above
            // the composer (the stack's 10 and 2 more), riding up with it as it grows
            // (`docs/voice.md` §3).
            if ListenPlayer.shared.isActive {
                ListenMiniPlayer()
                    .glassEffectID("listen", in: bottomGlass)
                    .padding(.bottom, 2)
                    .transition(ComposerView.rowAppears)
            }
            if let inspector = pilledInspector {
                InspectorPill(inspector: inspector)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(ComposerView.rowAppears)
            }
            SubagentBar(store: conversation.helpers, appearance: helperBarAppearance) { helperID, teamID in
                helperNavigator.openHelper(helperID, teamID)
            }
        }
    }

    private var helperBarAppearance: BotAppearance {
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

    #if os(macOS)
    private static let bottomBarMaxWidth: CGFloat = 720
    #else
    private static let bottomBarMaxWidth: CGFloat = Theme.readableWidth + 40
    #endif

    // MARK: Toolbar

    /// One set of items for every chat, Bot or not: what changes is inside them. Two toolbars, one
    /// for each, made switching between a chat and a Bot's chat rebuild every item of the window's
    /// toolbar and lay it out again, much of the switch on the Mac (`docs/chat.md` §4).
    ///
    /// On the Mac an item is also replaced, and the toolbar laid out again, whenever the views in
    /// it change kind: a title that is the model picker in one chat and the Bot's title in the
    /// next, or ··· in place of New Chat. So there each item keeps one kind of view. The title
    /// switches inside a stack, which is a single view whatever it holds, and Routines, New Chat
    /// and ··· are always there, each hidden where it doesn't belong.
    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        #if os(macOS)
        ToolbarItem(placement: .principal) {
            ZStack {
                chatTitle
            }
        }
        .hidden(sidebarShowsOverChat)
        inspectorToolbarItem
        ToolbarItem(placement: .primaryAction) {
            BotCardsToolbarButton(model: botCards, groups: botCardsToolbarGroups ?? 3)
        }
        .hidden(botCardsToolbarGroups == nil)
        ToolbarItem(placement: .primaryAction) {
            routinesButton
        }
        .hidden(!isBotChat || windowIsNarrow)
        ToolbarItem(placement: .primaryAction) {
            newChatButton
        }
        .hidden(isBotChat)
        ToolbarItem(placement: .primaryAction) {
            botMenu
        }
        .hidden(!isBotChat)
        #else
        ToolbarItem(placement: .principal) {
            chatTitle
        }
        if barIsVertical {
            verticalToolbar
        } else {
            inspectorToolbarItem
            // Hiding a toolbar item needs iOS 26.4, so before it the item is left out.
            if let groups = botCardsToolbarGroups {
                ToolbarItem(placement: .primaryAction) {
                    BotCardsToolbarButton(model: botCards, groups: groups)
                }
            }
            if isBotChat, !windowIsNarrow {
                ToolbarItem(placement: .primaryAction) {
                    routinesButton
                }
            }
            ToolbarItem(placement: .primaryAction) {
                if isBotChat {
                    botMenu
                } else {
                    newChatButton
                }
            }
        }
        #endif
    }

    #if os(iOS)
    /// The iPhone Duo's vertical bar, top to bottom (`docs/chat.md` §4): Back, New Chat pinned
    /// right under it in every chat, then a Bot's Routines, the Inspector, the Bot's cards and
    /// More. When the bar runs short, the group moves into the system's More from the bottom up,
    /// the Bot's own More included, so one More shows; Back and New Chat stay.
    @ToolbarContentBuilder
    private var verticalToolbar: some ToolbarContent {
        ToolbarItem(placement: .pinnedAction) {
            newChatButton
        }
        .keptInBar()
        if isBotChat {
            ToolbarItem(placement: .primaryAction) {
                routinesButton
            }
        }
        inspectorToolbarItem
        if let groups = botCardsToolbarGroups {
            ToolbarItem(placement: .primaryAction) {
                BotCardsToolbarButton(model: botCards, groups: groups)
            }
        }
        if isBotChat {
            ToolbarItem(placement: .primaryAction) {
                botMenu
            }
        }
    }
    #endif

    private var isBotChat: Bool { roster != nil && conversation.botName != nil }

    // MARK: The Bot's cards

    /// The Bot's cards across its boards, for a Bot Chat (`docs/bots-groups-skills.md` §1.4).
    private var botCards: BotCardsModel? {
        guard roster != nil, let name = conversation.botName else { return nil }
        return workspace.botCards(for: name)
    }

    #if os(iOS)
    private func showSize(_ size: CGSize) {
        let moves = LayoutBucket.moves(
            screenSize, to: size, step: 16, widthMarks: [WindowLayout.sidebarCutoff, 824, 948],
            comparedWidth: windowWidth > 0 ? windowWidth : nil
        )
        if moves { screenSize = size }
    }
    #endif

    private var botCardsPlacement: BotCardsPlacement {
        BotCardsPlacement.resolve(
            chatWidth: screenSize.width, usesInspectorPanel: usesInspectorPanel,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
    }

    /// The groups the toolbar item shows, or nil when the cards aren't in the toolbar.
    private var botCardsToolbarGroups: Int? {
        guard let botCards, botCards.isShown, case .toolbar(let groups) = botCardsPlacement else { return nil }
        return groups
    }

    #if !os(macOS)
    /// Typing with little height left hides the cards pill, so the composer and the chat get its row.
    private func refitCardsPill() {
        let fits = !composerFocused || ChatBarRoom.fitsCardsPill(
            top: cardsFrames.topBar, bottom: cardsFrames.barBottom, accessibilitySize: dynamicTypeSize.isAccessibilitySize
        )
        guard fits != cardsPillFits else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { cardsPillFits = fits }
    }
    #endif

    private var botCardsPanelIsOpen: Bool {
        guard let botCards, botCards.isOpen, cardsPillFits, case .bar(_, true, _) = botCardsPlacement else { return false }
        return true
    }

    /// The Bot Screen's status is asked while the chat shows with Bot Mode up (`docs/inspector.md` §2.6).
    private var asksScreenStatus: Bool { isActive && roster?.isConnected == true }
    private var screenStatusTaskID: String { "\(conversation.id)-\(asksScreenStatus)" }

    /// The open panel's layer, which reaches under the bars.
    private var botCardsLayer: some View {
        Color.clear
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardsFrames.layer = $0 }
            .overlay(alignment: .topLeading) { botCardsPanel }
            .ignoresSafeArea()
            .animation(reduceMotion ? .easeOut(duration: 0.2) : .snappy(duration: 0.3), value: botCardsPanelIsOpen)
    }

    /// The open list, laid over the pill and ending 12 pt above the composer.
    @ViewBuilder
    private var botCardsPanel: some View {
        if botCardsPanelIsOpen, let botCards, let pill = cardsFrames.pill,
           case .bar(_, _, let isLarge) = botCardsPlacement {
            BotCardsPanel(model: botCards, isLarge: isLarge, maxHeight: botCardsPanelHeight(below: pill))
                .frame(width: pill.width)
                .padding(.leading, max(0, pill.minX - cardsFrames.layer.minX))
                .padding(.top, max(0, pill.minY - cardsFrames.layer.minY))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.92, anchor: panelAnchor(pill)).combined(with: .opacity))
        }
    }

    /// The room from the pill's top to 12 pt above the composer, never past the chat's own bottom.
    private func botCardsPanelHeight(below pill: CGRect) -> CGFloat {
        let chatLayer = cardsFrames.chatLayer
        let bottom = min(cardsFrames.barTop ?? chatLayer.maxY, chatLayer.maxY)
        return max(160, bottom - pill.minY - 12)
    }

    /// The pill's top centre in the panel's layer, where the panel grows from.
    private func panelAnchor(_ pill: CGRect) -> UnitPoint {
        let layer = cardsFrames.layer
        guard layer.width > 0, layer.height > 0 else { return .top }
        return UnitPoint(x: (pill.midX - layer.minX) / layer.width, y: (pill.minY - layer.minY) / layer.height)
    }

    private func closeBotCardsPanel() {
        if botCardsPanelIsOpen { botCards?.setOpen(false) }
    }

    @ViewBuilder
    private var chatTitle: some View {
        if let roster, let name = conversation.botName {
            BotChatTitle(roster: roster, botName: name, conversation: conversation)
        } else {
            ModelPickerButton(conversation: conversation, workspace: workspace)
        }
    }

    private var routinesButton: some View {
        Button {
            if let roster, let name = conversation.botName {
                roster.routinesBot = name
            }
        } label: {
            // A Label, so the iPhone Duo's vertical bar shows its title; a bar across the top
            // shows the glyph, as before. The Mac keeps its glyph.
            #if os(macOS)
            Image(systemName: "alarm")
            #else
            Label("Routines", systemImage: "alarm")
            #endif
        }
        .accessibilityLabel("Routines")
        .accessibilityIdentifier("chat.routines")
        .help("Routines")
    }

    /// The Bot's ···; empty outside a Bot's chat, where the Mac keeps it hidden.
    private var botMenu: some View {
        Menu {
            if let roster, let name = conversation.botName {
                if conversation.isOtherBotChat {
                    // Another chat's own actions first, then the Bot's (`docs/bots-groups-skills.md` §1.2b).
                    if let id = BotChats.parse(key: conversation.stableKey ?? "")?.chatID,
                       let chat = roster.chats(of: name).first(where: { $0.id == id }) {
                        BotChatActions(roster: roster, botName: name, chat: chat, running: roster.chatState(name, chat).running)
                        Divider()
                    }
                    Button("Edit Bot…", systemImage: "slider.horizontal.3") { roster.editingBot = name }
                    Button("Routines…", systemImage: "alarm") { roster.routinesBot = name }
                    if let bot = roster.bot(named: name) {
                        Button("Copy @\(bot.mentionTag)", systemImage: "at") { Pasteboard.copy("@\(bot.mentionTag)") }
                    }
                } else if let bot = roster.bot(named: name) {
                    BotActions(roster: roster, bot: bot)
                }
                Divider()
                if conversation.offersOpenScreen {
                    Button("Open Screen", systemImage: InspectorTab.Kind.screen.symbol) {
                        conversation.inspector.open(.screen)
                    }
                }
                Button("Compact Chat", systemImage: "arrow.down.right.and.arrow.up.left") {
                    conversation.draft = "/compact"
                    conversation.send()
                }
                .disabled(conversation.isWorking || conversation.sessionID == nil)
                Divider()
                // Archive and Start Fresh (`startFreshMenu`, `docs/bots-groups-skills.md` §1.5).
                let busy = conversation.isWorking || roster.isStartingFresh(name)
                Button {
                    roster.startFresh[name] = .confirming
                } label: {
                    Label("Archive and Start Fresh…", systemImage: "archivebox")
                    #if !os(macOS)
                    if busy { Text("Stop the reply first") }
                    #endif
                }
                .disabled(busy || conversation.sessionID == nil)
                #if os(macOS)
                .help(busy ? "Stop the reply first" : "Keeps this chat archived on Hermes and opens a new one")
                #endif
            }
        } label: {
            #if os(macOS)
            Image(systemName: "ellipsis")
            #else
            Label("More", systemImage: "ellipsis")
            #endif
        }
        .accessibilityLabel("More")
        .accessibilityIdentifier("chat.more")
    }

    /// The Inspector's button (Mac, iPad): ink while the panel is open.
    @ToolbarContentBuilder
    private var inspectorToolbarItem: some ToolbarContent {
        if isWide {
            ToolbarItem(placement: .primaryAction) {
                InspectorToolbarButton(conversation: conversation)
            }
        }
    }

    private var newChatButton: some View {
        Button {
            workspace.startNewChat()
        } label: {
            #if os(macOS)
            Image(systemName: "square.and.pencil")
            #else
            Label("New Chat", systemImage: "square.and.pencil")
            #endif
        }
        #if os(macOS)
        .accessibilityLabel("New chat")
        #else
        // As the design names it, and as the chat list's New Chat reads; the identifier tells
        // the two apart.
        .accessibilityLabel("New Chat")
        .accessibilityIdentifier("chat.newChat")
        #endif
        #if os(macOS)
        .help("New chat (⌘N)")
        #else
        .help("New Chat (⌘N)")
        #endif
        .disabled(conversation.isEmpty && conversation.sessionID == nil)
    }
}

/// "Message <Bot>" from the Home Screen (`docs/bots-groups-skills.md` §1.1): the composer takes
/// focus once this is the chat on screen. The task runs after the update that switched chats, so
/// after `onChange(of: conversation.id)` has reset the focus.
private struct ComposerFocusRequest: ViewModifier {
    let workspace: BotWorkspace
    let conversation: ConversationModel
    /// A screen kept warm behind another route (Mac) leaves the request for when it shows.
    let isActive: Bool
    @Binding var focused: Bool
    #if os(macOS)
    /// Two Mac windows can show the same chat: only the one in front takes the request, so Esc in
    /// one window never moves focus in another (`docs/inspector.md` §2.10).
    @Environment(\.appearsActive) private var appearsActive
    #else
    private let appearsActive = true
    #endif

    /// A helper page over the chat is still sliding away: the request waits until it has gone, so
    /// the keyboard comes up with the chat on screen and the box lifts (`docs/helpers.md` §4).
    private var ready: Bool {
        isActive && appearsActive && conversation.helpers.shownPages == 0
    }

    private struct Key: Equatable {
        let ready: Bool
        let request: UUID?
        let chat: UUID
    }

    func body(content: Content) -> some View {
        let key = Key(ready: ready, request: workspace.composerFocusRequest, chat: conversation.id)
        return content.task(id: key) {
            guard ready, workspace.composerFocusRequest == conversation.id else { return }
            workspace.composerFocusRequest = nil
            focused = true
        }
    }
}

/// Sent, finished and needs-you taps. Changes within one chat count, not a switch to another chat
/// with other counts (the screen stays as chats change).
private struct ChatHaptics: ViewModifier {
    let conversation: ConversationModel
    let enabled: Bool

    private struct Count: Equatable {
        let chat: UUID
        let value: Int
    }

    private struct Request: Equatable {
        let chat: UUID
        let id: String?
    }

    private var sent: Count { Count(chat: conversation.id, value: conversation.sentTurns) }
    private var completed: Count { Count(chat: conversation.id, value: conversation.completedTurns) }
    private var approval: Request { Request(chat: conversation.id, id: conversation.pendingApproval?.id) }

    private func sameChat(_ old: Count, _ new: Count) -> Bool { enabled && old.chat == new.chat }

    func body(content: Content) -> some View {
        content
            .sensoryFeedback(.impact(weight: .light), trigger: sent, condition: sameChat)
            .sensoryFeedback(.success, trigger: completed, condition: sameChat)
            .sensoryFeedback(.warning, trigger: approval) { (old: Request, new: Request) -> Bool in
                enabled && old.chat == new.chat && new.id != nil
            }
    }
}

/// A chat on its way (`chatSkeleton`, `docs/chat.md` §4): the shape of a chat, newest at the
/// bottom as the transcript lays it out, so the messages arrive into the room they'll take
/// instead of replacing a spinner. It waits a beat before showing, so a fast load doesn't flash
/// it, and holds still: an idle placeholder doesn't wake the CPU.
private struct ChatSkeleton: View {
    @State private var shows = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            VStack(alignment: .leading, spacing: 30) {
                Spacer(minLength: 0)
                bubble(width: min(260, width * 0.5))
                reply(lines: [1, 0.96, 0.88, 0.52], width: width)
                bubble(width: min(180, width * 0.36))
                reply(lines: [1, 0.92, 0.64], width: width)
            }
            .frame(width: width, height: proxy.size.height, alignment: .bottom)
        }
        .frame(maxWidth: Theme.readableWidth)
        .padding(.horizontal, 20)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(shows ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Loading the chat"))
        // Gone as the chat fades in (`TranscriptView`'s `settled`): one crossfade, no blank frame.
        .transition(.opacity.animation(.easeOut(duration: 0.2)))
        .task {
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(.easeOut(duration: 0.25)) { shows = true }
        }
    }

    /// Your message: a bubble's height and shape, on the right.
    private func bubble(width: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: Theme.Radius.bubble, style: .continuous)
            .fill(Theme.surface)
            .frame(width: width, height: 44)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// A reply: lines of text, the last one short.
    private func reply(lines: [CGFloat], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(lines.indices, id: \.self) { index in
                Capsule()
                    .fill(Theme.surface)
                    .frame(width: width * lines[index], height: 12)
            }
        }
    }
}

/// Shown under the toolbar when Bot Mode's backend is unreachable or needs a sign-in.
private struct BotModeBanner: View {
    let roster: BotRoster

    var body: some View {
        switch roster.state {
        case .failed(let problem), .signInRequired(let problem):
            BotModeProblem(roster: roster, problem: problem)
                .padding(.horizontal, 12)
                .frame(maxWidth: Theme.readableWidth + 40)
        default:
            EmptyView()
        }
    }
}

/// Shown under the toolbar when the gateway can't be reached.
struct ConnectionBanner: View {
    let workspace: BotWorkspace
    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var signsIn = false

    var body: some View {
        if case .failed(let error) = workspace.connection, let refusal = error.accessRefusal {
            accessBanner(refusal)
        } else if case .failed(let error) = workspace.connection {
            let problem = Problem.of(error, in: workspace.problemContext)
            // Hermes's own words stay as it gave them; the app's own line names the gateway.
            let headline = error.errorDescription == error.problem.message ? problem.message : error.errorDescription ?? problem.message
            let action = problem.bannerAction
            HStack(spacing: 10) {
                Image(systemName: "bolt.horizontal.circle")
                    .foregroundStyle(Theme.warning)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Theme.primaryText)
                    if let suggestion = error.recoverySuggestion(in: workspace.problemContext) {
                        Text(problemCopy: suggestion)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Spacer(minLength: 8)
                Button(action.title) { perform(action) }
                    .cardButton()
                    .controlSize(.small)
            }
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: 16))
            // The banner has room for one button, so the error's domain and code are a long press
            // or a right-click away (`docs/errors.md` §5).
            .contextMenu {
                if let detail = problem.detail {
                    Button("Copy Details", systemImage: "doc.on.doc") { Pasteboard.copy(detail.text) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .frame(maxWidth: Theme.readableWidth + 40)
        }
    }

    /// An access gateway or proxy turned the app away before Hermes saw it (`accessTokenBanner`,
    /// `docs/connecting-and-voice.md` §11.5): what it said, and Access to fix it. A gateway that
    /// signs in in the browser signs in again right here (`chatAccessExpired`, §11.10).
    private func accessBanner(_ refusal: AccessRefusal) -> some View {
        HStack(spacing: 10) {
            Image(systemName: refusal.isSignIn ? "lock.shield.fill" : "xmark.shield")
                .foregroundStyle(refusal.isSignIn ? Theme.secondaryText : Theme.danger)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(refusal.bannerTitle)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                Text(refusal.bannerDetail(gateway: workspace.bot.name))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if refusal.isSignIn, workspace.bot.access?.method == .browserSignIn {
                Button("Sign In…") { signsIn = true }
                    .inkFilledButton()
                    .controlSize(.small)
            } else {
                Button("Access") {
                    router?.sheet = .editGateway(workspace.bot)
                }
                .inkFilledButton()
                .controlSize(.small)
            }
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .padding(.horizontal, 12)
        .padding(.top, 4)
        .frame(maxWidth: Theme.readableWidth + 40)
        .accessSignIn(isPresented: $signsIn, gateway: workspace.bot.baseURL, identity: app.clientIdentity(for: workspace.bot)) { session in
            let bot = workspace.bot
            guard let session else {
                // The page closed without a sign-in: look again, so the banner says what's true.
                Task { await workspace.connect() }
                return
            }
            do {
                try app.saveAccessSession(session, for: bot.id)
            } catch {
                ConnectionLog.logger.error("access: couldn't keep the sign-in: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            }
        }
    }

    /// The banner's button (`docs/errors.md` §2): Edit Gateway for a key, the Settings pane for
    /// the cause it shows (`docs/setup.md` §4.15), otherwise one more connect.
    private func perform(_ action: Problem.Action) {
        switch action {
        case .editGateway: router?.sheet = .editGateway(workspace.bot)
        case .openSettings(let page): DeviceSetup.openSettings(page == .localNetwork ? .localNetwork : .app)
        default: Task { await workspace.connect() }
        }
    }
}

/// Where helpers show (`docs/helpers.md` §3) outside the Inspector: on iPhone the Team page and a
/// helper push onto the chat's stack. The Team tab is the Inspector's (`InspectorPresentation`).
/// The chat's toolbar. On the Mac it steps out behind another route, so the window's toolbar is
/// that route's alone. Its own modifier, so the screen's chain stays within the type checker's
/// reach and SwiftUI can compare it on its own.
private struct ChatToolbar<Items: ToolbarContent>: ViewModifier {
    let isActive: Bool
    let items: Items

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .toolbar {
                if isActive { items }
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #else
        content.toolbar { items }
        #endif
    }
}

/// What the chat asks before it acts.
private struct ChatAlerts: ViewModifier {
    @Bindable var conversation: ConversationModel
    let roster: BotRoster?

    func body(content: Content) -> some View {
        content
            // Hermes asks before switching to an expensive model (`config.set` → `confirm_required`).
            .alert(
                String(localized: "Switch to \(ModelNames.display(conversation.modelConfirmation?.selection.model ?? ""))?"),
                isPresented: Binding(get: { conversation.modelConfirmation != nil }, set: { if !$0 { conversation.modelConfirmation = nil } }),
                presenting: conversation.modelConfirmation
            ) { confirmation in
                Button(String(localized: "Switch")) { conversation.confirmModel(confirmation) }
                Button(String(localized: "Keep Current Model"), role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message.isEmpty ? String(localized: "Hermes asks before switching to this model.") : confirmation.message)
            }
            // /restart while replies run on the gateway asks first (`alertRestartRunning`).
            .restartWarning($conversation.pendingRestart)
            .modifier(StartFreshAlerts(roster: roster, botName: conversation.botName, botTitle: conversation.botName.flatMap(conversation.botTitle)))
    }
}

private struct HelperPresentation: ViewModifier {
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let navigator: HelperNavigator
    /// The Inspector sits beside the chat; otherwise a helper or team can cover the chat in a sheet.
    let usesPanel: Bool

    func body(content: Content) -> some View {
        let store = conversation.helpers
        let approvalWaits = !conversation.approvalQueue.isEmpty
        content
            // An approval that waits is never hidden under a helper's thread: a pushed page pops
            // and an Inspector sheet closes so the approval card shows.
            .onChange(of: approvalWaits, initial: true) { _, waiting in
                if HelperThreadVisibility(surface: .pushedPage, approvalWaits: waiting).closes,
                   store.pushedHelper != nil {
                    store.closePushedHelper()
                }
                let inspectorSurface: HelperThreadSurface = usesPanel ? .sidePanel : .inspectorSheet
                if HelperThreadVisibility(surface: inspectorSurface, approvalWaits: waiting).closes,
                   store.shownHelper != nil {
                    conversation.inspectorIfLoaded?.isPresented = false
                }
            }
            .navigationDestination(item: Binding(
                get: { store.pushedHelper },
                set: { store.pushedHelper = $0 }
            )) { helperID in
                HelperDetailView(store: store, conversation: conversation, workspace: workspace, helperID: helperID, style: .page)
            }
    }
}

/// What the slot above the composer shows: a card, the next one, or the dock while you type. The
/// contents blur across. The dock's glass is its own: sharing the card's, the change from one to
/// the other happened in a frame; as two, one flows into the other.
private struct DockSlot: ViewModifier {
    let id: String
    let glass: Namespace.ID

    func body(content: Content) -> some View {
        content
            .glassEffectID(id, in: glass)
            .transition(.blurReplace)
    }
}

/// Calls `changed` when the chat's draft changes, and draws nothing. It's mounted only while the
/// Bot's cards are open, so a keystroke otherwise reads no draft outside the composer
/// (`docs/chat.md` §3c).
private struct DraftWatcher: View {
    let conversation: ConversationModel
    let changed: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: conversation.draft) { changed() }
    }
}

/// The chat's ties to its Inspector that don't need the Inspector made: the Changes sheet and
/// where the Inspector would show (`docs/inspector.md` §1).
private struct ChatInspectorHooks: ViewModifier {
    let conversation: ConversationModel
    let usesPanel: Bool

    func body(content: Content) -> some View {
        content
            // A turn's Changes row where the Inspector isn't beside the chat (`docs/chat.md` §1).
            .sheet(item: changesSheet) { target in
                TurnChangesSheet(target: target, changes: { conversation.changes(forTurn: $0) }) { path in
                    // The sheet goes first: the Inspector's own sheet rises once it's down.
                    Task {
                        try? await Task.sleep(for: .milliseconds(450))
                        conversation.inspector.openFile(path)
                    }
                }
            }
            // The screen stays as chats change: each chat learns where its Inspector shows, and
            // hands it on if it ever makes one.
            .task(id: "\(ObjectIdentifier(conversation).hashValue)-\(usesPanel)") {
                conversation.inspectorIsPanel = usesPanel
            }
    }

    private var changesSheet: Binding<TurnChangesTarget?> {
        Binding(
            get: { conversation.shownInspector?.changesSheet },
            set: { conversation.inspectorIfLoaded?.changesSheet = $0 }
        )
    }
}

#if os(iOS)
/// A size measured but not shown: a class, so writing it doesn't redraw the view holding it.
private final class MeasuredSize {
    var size = CGSize.zero
}
#endif

/// Where the Bot's open cards are laid: the pill, the chat's layer, the panel's own layer and where
/// the bottom bar begins, in the window. Observable, so a frame that moves redraws only what reads
/// it, and the screen reads them only while the panel is open. As the screen's own state each one
/// redrew the whole chat whenever it moved: on every frame of a keyboard's slide, and on every
/// pass while a card settled into the dock (`docs/chat.md` §3c).
@Observable
private final class BotCardsFrames {
    var pill: CGRect?
    var chatLayer: CGRect = .zero
    /// The open panel's own layer, which reaches under the bars.
    var layer: CGRect = .zero
    /// The open cards end 12 pt above the bottom bar.
    var barTop: CGFloat?
    /// The top bar's upper edge and the bottom bar's lower one, for whether the pill fits between.
    @ObservationIgnored var topBar: CGFloat?
    @ObservationIgnored var barBottom: CGFloat?
}

/// What the chat shows from its measurements: how far the centred composer is raised in an empty
/// chat, and where the top bar (and any banner under it) ends, which menus above the composer
/// stop at. In whole points, written only when they change. Observable, so a new measurement
/// redraws the bar's padding or its menus' ceiling (`ComposerLift`, `ChatBottomBar`) and never
/// the screen: as the screen's own state, a launch redrew the chat and its composer for each of
/// the seven measurements it took to settle (`docs/chat.md` §3c).
@Observable
private final class ChatMetrics {
    var lift: CGFloat = 0
    var ceiling: CGFloat?
}

/// Raises the bottom bar of an empty chat by the measured lift.
private struct ComposerLift: ViewModifier {
    let metrics: ChatMetrics
    let base: CGFloat

    func body(content: Content) -> some View {
        content.padding(.bottom, base + metrics.lift)
    }
}

/// The bottom bar clear of the fold, its menus stopping at the measured top bar.
private struct ChatBottomBar<Bar: View>: ViewModifier {
    let metrics: ChatMetrics
    let bar: Bar

    func body(content: Content) -> some View {
        content.bottomBarClearOfFold(ceiling: metrics.ceiling) { bar }
    }
}

/// The heights the centred composer's lift is worked out from, in whole points. Content plus bar
/// is the same however high the composer sits, so the lift never feeds back into itself. A class,
/// so writing a height redraws nothing; only a changed lift does.
private final class ChatHeights {
    var content: CGFloat = 0
    var bar: CGFloat = 0
    var composer: CGFloat = 0
    var chips: CGFloat = 0
    /// Raises the composer so it sits a little above the middle of the chat, leaving room above
    /// it for the greeting.
    func lift(isWide: Bool) -> CGFloat {
        guard content > 0, bar > 0 else { return 0 }
        let total = content + bar
        let bottomPadding: CGFloat = isWide ? 14 : 6
        let fromBottom = total * 0.5 - composer / 2 - chips - bottomPadding
        return max(0, min(fromBottom, total - composer - chips - 220)).rounded()
    }
}

// MARK: - Content kept warm

/// One chat's content under the screen's bars: its transcript, or what shows before it has one.
/// Built per chat, so a chat kept warm behind the shown one keeps its own (`WarmChatStack`).
struct ChatContent: View {
    let conversation: ConversationModel
    let workspace: BotWorkspace
    /// Wide layouts centre the composer on an empty chat.
    let centersComposer: Bool
    @Binding var composerFocused: Bool
    /// The ended call's card on an empty chat has its transcript open (`docs/voice.md` §4.3d).
    @State private var showsEmptyCallLines = false

    /// Set when this is a Bot's Bot Chat.
    private var roster: BotRoster? {
        conversation.isBotChat ? workspace.roster : nil
    }

    /// The chat's title: its Bot's name in a Bot Chat, otherwise the session's title.
    static func title(of conversation: ConversationModel, workspace: BotWorkspace) -> String {
        if conversation.isBotChat, let roster = workspace.roster, let name = conversation.botName {
            return roster.bot(named: name)?.title ?? name
        }
        guard let key = conversation.stableKey, let session = workspace.session(forKey: key) else { return "" }
        return session.displayTitle
    }

    /// Who reads this chat's replies aloud (`docs/voice.md` §3).
    private var listenContext: ListenContext {
        let audio = conversation.audioBackend
        let speaker = conversation.botName.map { roster?.bot(named: $0)?.title ?? $0 } ?? "Hermes"
        var appearance = BotAppearance(profile: "hermes")
        if let roster = workspace.roster {
            if let name = conversation.botName, let bot = roster.bot(named: name) {
                appearance = roster.appearance(for: bot)
            } else if let main = roster.visibleBots.first(where: \.isDefault) {
                appearance = roster.appearance(for: main)
            }
        }
        let title = Self.title(of: conversation, workspace: workspace)
        // When Listen falls back to this device's voice, the mini player says why (`docs/voice.md` §6.1).
        let setup = VoiceSetup.of(workspace)
        let botName = conversation.botName
        let note = setup.status("listen", profile: botName).flatMap { $0.state == .limited ? $0 : nil }
        return ListenContext(title: title.isEmpty ? speaker : title, speaker: speaker, appearance: appearance,
                             backend: audio?.client, profile: audio?.profile, setupNote: note,
                             onSpeechFailure: { [weak setup] why in setup?.noteSpeechFailure(why, profile: botName) })
    }

    var body: some View {
        switch conversation.loadState {
        case .idle where conversation.isEmpty && !conversation.isKnownEmpty,
             .loading where conversation.isEmpty:
            // An existing chat on its way: no greeting, no centred composer, and the chat's shape
            // if it takes a moment.
            ChatSkeleton()
        case .failed(let problem) where conversation.isEmpty:
            ChatLoadProblem(problem: problem, conversation: conversation)
        default:
            if conversation.isEmpty, let roster, let name = conversation.botName {
                if roster.hasLoaded || roster.state.isOnline {
                    VStack(spacing: 0) {
                        if let endedCall = TalkCenter.shared.emptyChatRecord(for: conversation) {
                            CallSummaryCard(
                                record: endedCall,
                                showsTurns: $showsEmptyCallLines,
                                onTalkAgain: { TalkCenter.shared.start(conversation: conversation, workspace: workspace) }
                            )
                            .frame(maxWidth: 680)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                        }
                        BotHelloView(
                            roster: roster,
                            botName: name,
                            conversation: conversation,
                            workspace: workspace,
                            centersComposer: centersComposer,
                            composerFocused: $composerFocused
                        )
                    }
                } else {
                    ChatSkeleton()
                }
            } else if conversation.isEmpty {
                VStack(spacing: 0) {
                    if let endedCall = TalkCenter.shared.emptyChatRecord(for: conversation) {
                        CallSummaryCard(
                            record: endedCall,
                            showsTurns: $showsEmptyCallLines,
                            onTalkAgain: { TalkCenter.shared.start(conversation: conversation, workspace: workspace) }
                        )
                        .frame(maxWidth: 680)
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                    }
                    EmptyChatView(
                        workspace: workspace,
                        conversation: conversation,
                        centersComposer: centersComposer,
                        composerFocused: $composerFocused
                    )
                }
            } else {
                Group {
                    #if os(iOS)
                    // A tap on the chat puts the keyboard away, as dragging it down does.
                    TranscriptView(conversation: conversation, workspace: workspace, onTap: composerFocused ? { composerFocused = false } : nil)
                    #else
                    TranscriptView(conversation: conversation, workspace: workspace)
                    #endif
                }
                // Voice messages and the Bot's audio play from the chat's gateway; replies are
                // read in the Bot's voice (`docs/voice.md` §2, §3).
                .environment(\.clipBackend, conversation.audioBackend?.client)
                .environment(\.listenContext, listenContext)
                .task(id: workspace.roster?.isConnected) {
                    await VoiceSetup.of(workspace).checkIfStale(profile: conversation.botName)
                }
            }
        }
    }
}

/// A gateway's count of something asked for. The Mac's chat screen stays from one gateway to the
/// next, so a count is only news beside the same gateway's.
private struct GatewayCount: Equatable {
    var gateway: UUID
    var count: Int
}

/// The shown chat's content over the few kept built behind it (`docs/chat.md` §3c): going back to
/// one of those shows it as it was left, scroll place included, without building its transcript
/// again. The hidden ones can't be touched, focused or read by VoiceOver, and their motion is
/// paused. They go, least recently shown first, past `capacity`, on a memory warning, with
/// another gateway, and once their chat is deleted or let go of (`BotWorkspace.loadedConversation`).
private struct WarmChatStack: View {
    let conversation: ConversationModel
    let workspace: BotWorkspace
    /// How many hidden chats it keeps (`WarmPool.capacity(isMac:isPad:isRegularWidth:)`).
    let capacity: Int
    let isWide: Bool
    @Binding var composerFocused: Bool
    @State private var pool: WarmPool<ObjectIdentifier>
    /// The chats the pool's entries stand for.
    @State private var chats: [ObjectIdentifier: ConversationModel] = [:]

    init(conversation: ConversationModel, workspace: BotWorkspace, capacity: Int, isWide: Bool, composerFocused: Binding<Bool>) {
        self.conversation = conversation
        self.workspace = workspace
        self.capacity = capacity
        self.isWide = isWide
        _composerFocused = composerFocused
        _pool = State(initialValue: WarmPool(capacity: capacity))
    }

    var body: some View {
        let shown = ObjectIdentifier(conversation)
        ZStack {
            ForEach(entries, id: \.self) { key in
                if let chat = key == shown ? conversation : chats[key] {
                    let isShown = key == shown
                    ChatContent(
                        conversation: chat,
                        workspace: workspace,
                        centersComposer: isWide && chat.isKnownEmpty,
                        composerFocused: isShown ? $composerFocused : .constant(false)
                    )
                    .modifier(WarmEntry(isShown: isShown))
                }
            }
        }
        .onChange(of: shown, initial: true) { keep(conversation) }
        .onChange(of: capacity) { _, capacity in forget(pool.setCapacity(capacity)) }
        // A chat deleted, or let go of by the gateway's window, goes from here too.
        .onChange(of: entries) { forget(pool.removeHidden { !isLoaded(chats[$0]) }) }
        .onChange(of: ObjectIdentifier(workspace)) {
            pool.removeAll()
            chats = [:]
            keep(conversation)
        }
        .onReceive(MemoryWarning.publisher) { _ in forget(pool.removeHidden()) }
    }

    /// The pool's chats still loaded, in a stable order, with the shown one. With no room for
    /// hidden ones only the shown one, so the last chat never lingers for a frame.
    private var entries: [ObjectIdentifier] {
        let shown = ObjectIdentifier(conversation)
        guard pool.capacity > 0 else { return [shown] }
        var keys = pool.keys.filter { $0 == shown || isLoaded(chats[$0]) }
        if !keys.contains(shown) { keys.append(shown) }
        return keys
    }

    private func isLoaded(_ chat: ConversationModel?) -> Bool {
        guard let chat else { return false }
        return workspace.loadedConversation(id: chat.id) === chat
    }

    private func keep(_ chat: ConversationModel) {
        let key = ObjectIdentifier(chat)
        chats[key] = chat
        forget(pool.show(key))
    }

    private func forget(_ keys: [ObjectIdentifier]) {
        for key in keys { chats[key] = nil }
    }
}

/// A chat kept warm: drawn, but out of sight, out of reach and still.
private struct WarmEntry: ViewModifier {
    let isShown: Bool

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .disabled(!isShown)
            .accessibilityHidden(!isShown)
            .transformEnvironment(\.pausesDecorativeMotion) { if !isShown { $0 = true } }
            .zIndex(isShown ? 1 : 0)
    }
}

/// The system asking the app to use less memory: iOS's memory warning, the Mac's memory pressure.
/// What the app keeps only to be quick (`WarmChatStack`) lets go when it comes.
enum MemoryWarning {
    #if os(macOS)
    nonisolated static let name = Notification.Name("HermesMemoryWarning")
    /// Started on first use, and kept for the app's life.
    private static let source: any DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { NotificationCenter.default.post(name: MemoryWarning.name, object: nil) }
        source.activate()
        return source
    }()
    #endif

    static var publisher: NotificationCenter.Publisher {
        #if os(macOS)
        _ = source
        return NotificationCenter.default.publisher(for: name)
        #else
        return NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
        #endif
    }
}
