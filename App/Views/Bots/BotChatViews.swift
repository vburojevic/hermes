import HermesKit
import SwiftUI

/// The Bot Chat's title: face, name and a line under it (`docs/bots-groups-skills.md` §1.1). While
/// the Bot works only the face changes (eyes up while it thinks, a glance while it works): the
/// chat's live line says what it's doing, and the title keeps the handle. When the turn waits for
/// the person, the line says so in orange, in the chat list's words, and the face goes still
/// (`docs/chat.md` §4a).
struct BotChatTitle: View {
    let roster: BotRoster
    let botName: String
    let conversation: ConversationModel

    @State private var isDelighted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bot: BotProfile? { roster.bot(named: botName) }

    /// The other chat on screen (`docs/bots-groups-skills.md` §1.2b); nil in the Bot Chat. A new
    /// chat Hermes hasn't made yet has no id.
    private var otherChat: (id: String?, title: String)? {
        guard conversation.isOtherBotChat else { return nil }
        let id = BotChats.parse(key: conversation.stableKey ?? "")?.chatID
        let chat = id.flatMap { id in roster.chats(of: botName).first { $0.id == id } }
        return (id, chat?.displayTitle ?? String(localized: "New chat"))
    }

    /// What the Bot is doing (`docs/bot-faces.md` §5.1): thinking and working with the turn, a happy
    /// squint when a reply lands, listening while the person types or dictates, asleep offline. Idle
    /// while it needs the person: the turn has stopped until they answer. Working while the title
    /// says it works in the background, as its face on the grid does.
    private func mood(for status: BotHeaderStatus) -> BotMood {
        if isDelighted, !conversation.isWorking { return .happy }
        if case .needsYou = status, roster.isConnected { return .idle }
        let mood = conversation.faceMood(isOnline: roster.isConnected)
        if case .background = status, roster.isConnected, mood == .idle || mood == .sleeping { return .working }
        return mood
    }

    /// This chat's turn runs, here or in Hermes's one-shot process answering another Bot.
    private var chatWorks: Bool {
        conversation.isWorking || conversation.runsElsewhere || roster.botSlot(botName).elsewhere != nil
    }

    /// Only what the turn waits for is read from it, never its steps or words: the Mac rebuilds the
    /// toolbar item each time the title changes.
    private var status: BotHeaderStatus {
        BotHeaderStatus(
            line: LiveActivity.waitingLine(for: conversation),
            chatWorks: chatWorks,
            // The Bot's presence is the Bot Chat's to show; another chat names itself instead.
            isActive: !conversation.isOtherBotChat && roster.isActive(botName),
            isBusy: !conversation.isOtherBotChat && roster.isBusy(botName)
        )
    }

    private func subtitle(for status: BotHeaderStatus, bot: BotProfile?) -> String {
        // Another chat says which chat it is, unless the turn waits for the person.
        if let otherChat, status == .handle { return otherChat.title }
        return switch status {
        case .handle: "@\(bot?.mentionTag ?? botName)"
        case .activeNow: String(localized: "Active now")
        case .background: String(localized: "Working in the background")
        case .needsYou(let need): ActivityLine.waiting(need).text
        }
    }

    private func color(for tone: BotHeaderStatus.Tone) -> Color {
        switch tone {
        case .quiet: Theme.tertiaryText
        case .success: Theme.success
        case .needsYou: Theme.warning
        }
    }

    #if os(macOS)
    private var nameFont: Font { .body.weight(.semibold) }
    private var lineFont: Font { .subheadline }
    /// The words keep a least width so the face and the name stay put when the line changes.
    private var wordsWidth: ClosedRange<CGFloat>? { 128...184 }
    private var trailingPadding: CGFloat { 12 }
    #else
    private var nameFont: Font { .subheadline.weight(.semibold) }
    private var lineFont: Font { .caption }
    private var wordsWidth: ClosedRange<CGFloat>? {
        UIDevice.current.userInterfaceIdiom == .pad ? 134...158 : nil
    }
    /// An iPhone's toolbar draws no capsule around the title and leaves it little room: the words
    /// take the end, so "Waiting for your approval" fits whole at the default size.
    private var trailingPadding: CGFloat {
        UIDevice.current.userInterfaceIdiom == .pad ? 12 : 0
    }
    #endif

    var body: some View {
        let bot = self.bot
        let status = self.status
        let name = bot?.title ?? botName
        let subtitle = subtitle(for: status, bot: bot)
        Menu {
            BotChatMenu(roster: roster, botName: botName, current: otherChat.map { $0.id ?? "" })
        } label: {
            HStack(spacing: 9) {
                if let bot {
                    BotFace(appearance: roster.appearance(for: bot), size: 32, mood: mood(for: status), boopable: true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    Text(name)
                        .font(nameFont)
                        .foregroundStyle(Theme.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .overlay(alignment: .trailing) {
                            // The chevron says the title holds the Bot's chats (§1.2b).
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Theme.tertiaryText)
                                .offset(x: 14)
                                .accessibilityHidden(true)
                        }
                    // A little ticker: the new status rolls up as the old one leaves.
                    ZStack(alignment: .leading) {
                        Text(subtitle)
                            .font(lineFont)
                            .foregroundStyle(color(for: status.tone))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .id(subtitle)
                            .transition(reduceMotion ? .opacity : .asymmetric(
                                insertion: .offset(y: 9).combined(with: .opacity),
                                removal: .offset(y: -9).combined(with: .opacity)
                            ))
                    }
                    .clipped()
                }
                .frame(minWidth: wordsWidth?.lowerBound, maxWidth: wordsWidth?.upperBound, alignment: .leading)
            }
            // The face sits as far from the capsule's end as from its top; the text gets room to breathe.
            .padding(.leading, 9)
            .padding(.trailing, trailingPadding)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        #if os(macOS)
        .keyboardShortcut("c", modifiers: [.control, .command])
        #endif
        // The toolbar keeps its size at the accessibility sizes; a long press shows it larger.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityShowsLargeContentViewer {
            Label {
                Text("\(name)\n\(subtitle)")
            } icon: {
                if let bot {
                    BotFace(appearance: roster.appearance(for: bot), size: 32, mood: mood(for: status))
                }
            }
        }
        .accessibilityLabel(Text("\(name), \(subtitle)"))
        .accessibilityIdentifier("botChatTitle")
        .accessibilityHint("Shows this Bot's chats")
        #if os(macOS)
        .help("\(name)\n\(subtitle)")
        #endif
        .hermesTip(BotFaceTip())
        .task {
            WelcomeProgress.shared.mark(.meetBots)
            await BotFaceTip.botChatOpened.donate()
        }
        .animation(.spring(response: 0.38, dampingFraction: 0.85), value: subtitle)
        .task(id: conversation.completedTurns) {
            guard conversation.completedTurns > 0 else { return }
            isDelighted = true
            try? await Task.sleep(for: .seconds(1.8))
            isDelighted = false
        }
    }
}

/// A Bot Chat before the first message: the Bot introduces itself.
struct BotHelloView: View {
    let roster: BotRoster
    let botName: String
    @Bindable var conversation: ConversationModel
    let workspace: BotWorkspace
    let centersComposer: Bool
    var composerFocused: Binding<Bool>

    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bot: BotProfile? { roster.bot(named: botName) }

    private var faceSize: CGFloat { 120 }

    /// Another chat starts with what it is (`docs/bots-groups-skills.md` §1.2b); the Bot Chat
    /// introduces the Bot.
    private var heading: String {
        let name = bot?.title ?? botName
        return conversation.isOtherBotChat ? String(localized: "A new chat with \(name)") : name
    }

    private var intro: String {
        if conversation.isOtherBotChat {
            let name = bot?.title ?? botName
            return String(localized: "\(name) starts fresh here, with the same memory and skills. Bot Chat keeps going on its own.")
        }
        return bot?.role ?? String(localized: "Your Bot keeps one continuous chat with you, its own memory, and routines that run on a schedule.")
    }

    private var mood: BotMood {
        conversation.faceMood(isOnline: roster.isConnected)
    }

    var body: some View {
        // Short spaces (landscape with the keyboard up) drop the hello, then everything.
        ViewThatFits(in: .vertical) {
            hello
            if !centersComposer {
                VStack {
                    Spacer(minLength: 0)
                    BotSuggestionChips(roster: roster, botName: botName, conversation: conversation, focused: composerFocused, centered: false)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                }
            }
            Color.clear
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.6, dampingFraction: 0.7).delay(0.05)) {
                appeared = true
            }
        }
    }

    private var hello: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(spacing: 14) {
                if let bot {
                    // Tap to boop: it squashes, smiles and sparkles (the face does it all).
                    BotFace(appearance: roster.appearance(for: bot), size: faceSize, mood: mood, boopable: true)
                        .scaleEffect(appeared || reduceMotion ? 1 : 0.6)
                        .opacity(appeared ? 1 : 0)
                }
                VStack(spacing: 6) {
                    Text(heading)
                        .font(.system(.title, weight: .semibold))
                        .foregroundStyle(Theme.primaryText)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(intro)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 440)
                }
                .padding(.horizontal, 24)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 6)
            }
            // Centred on iPad and Mac: the hello sits right above the composer, which the chat
            // screen lifts to the middle (and glides down on the first send).
            if centersComposer {
                Spacer().frame(height: 28)
            } else {
                Spacer(minLength: 24)
                BotSuggestionChips(roster: roster, botName: botName, conversation: conversation, focused: composerFocused, centered: false)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .opacity(appeared ? 1 : 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

/// Things to try in a Bot's first chat, plus its routines, as chips.
struct BotSuggestionChips: View {
    let roster: BotRoster
    let botName: String
    @Bindable var conversation: ConversationModel
    var focused: Binding<Bool>
    let centered: Bool

    private var suggestions: [(title: String, symbol: String, prompt: String)] {
        [
            (String(localized: "Introduce yourself"), "hand.wave", ConversationModel.kickoffText),
            (String(localized: "What can you do?"), "sparkles", String(localized: "What can you help me with? Give me a few ideas.")),
            (String(localized: "Set up a routine"), "alarm", String(localized: "Help me set up a daily routine for you: ")),
        ]
    }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            // Spelled out, not a ForEach: the Bot hello's ViewThatFits measures hidden layouts,
            // sometimes on SwiftUI's render thread, where a ForEach building its rows traps.
            let suggestions = suggestions
            HStack(spacing: 8) {
                chip(suggestions[0])
                chip(suggestions[1])
                chip(suggestions[2])
                Button {
                    roster.routinesBot = botName
                } label: {
                    ChipLabel(title: String(localized: "Routines"), symbol: "calendar.badge.clock")
                }
                .buttonStyle(PressableStyle())
            }
            .padding(.horizontal, 4)
        }
        .scrollClipDisabled()
        .frame(maxWidth: centered ? 680 : .infinity)
    }

    private func chip(_ suggestion: (title: String, symbol: String, prompt: String)) -> some View {
        Button {
            conversation.draft = suggestion.prompt
            focused.wrappedValue = true
        } label: {
            ChipLabel(title: suggestion.title, symbol: suggestion.symbol)
        }
        .buttonStyle(PressableStyle())
    }
}

/// A message another Bot sent this one (`message_agent`), shown as theirs, not the person's.
struct AgentMessageRow: View {
    let entry: UserEntry
    let sender: AgentSender
    let roster: BotRoster?

    /// A hand-off just arrived: the sender looks up at the Bot it's handing work to (in the
    /// header) for 0.6 s (`docs/bot-faces.md` §5.8); that Bot then starts thinking.
    @State private var handingOff = false

    var body: some View {
        let senderBot = roster?.bot(handle: sender.handle)
        BotMessageCard(
            appearance: senderBot.flatMap { bot in roster?.appearance(for: bot) },
            name: senderBot?.title ?? sender.name,
            handle: sender.handle,
            date: entry.timestamp,
            text: entry.text,
            look: handingOff ? CGVector(dx: 0.5, dy: -1) : nil
        )
        .task {
            guard senderBot != nil, let date = entry.timestamp, Date.now.timeIntervalSince(date) < 8 else { return }
            handingOff = true
            try? await Task.sleep(for: .seconds(0.6))
            handingOff = false
        }
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(entry.text) }
        }
    }
}

/// `botMessageCard`: a Bot's message in someone else's chat — its face, name, @handle and time
/// over the text, on a hairline card with no fill, the chat's full width. Bot Chats' hand-offs and
/// the welcome tour (`welcomeBots`).
struct BotMessageCard: View {
    let appearance: BotAppearance?
    let name: String
    let handle: String
    var date: Date?
    let text: String
    var look: CGVector?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let appearance {
                    BotFace(appearance: appearance, size: 22, look: look)
                } else {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Text("@\(handle)")
                    .font(.subheadline)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let date {
                    Spacer(minLength: 4)
                    Text(date, format: .dateTime.hour().minute())
                        .font(.caption)
                        .foregroundStyle(Theme.tertiaryText)
                        .fixedSize()
                }
            }
            // A Bot writes Markdown, rendered with a reply's rules (links through `WebLink`). A
            // long message folds to a few lines; a machine-style brief to its one-line summary.
            if let summary = HandoffBrief.summary(text) {
                HandoffBriefRow(summary: summary, text: text)
            } else {
                ExpandableText(text: text, markdown: true, tone: .primary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Message from \(name)"))
    }
}

/// `routineCard` (Elyx `blocks/transcript.elyx`): a routine's output, delivered into the Bot Chat
/// on schedule, always in full: an ink "Routine" tag, the routine's name and time over the output
/// as Markdown. A webhook's or a script's delivery is the same card with its own tag
/// (`docs/chat.md` §2a): never the person's bubble. The routine's name opens it in the Bot's
/// Routines. Listen reads it aloud, a scheduled report as a brief (`docs/voice.md` §3).
struct RoutineDeliveryRow: View {
    let entry: UserEntry
    let source: DeliverySource
    /// Opens the routine in its Bot's Routines; nil where there's none to open.
    var openSource: (() -> Void)?

    private var name: String { source.speaker }

    private var tag: (title: String, symbol: String) {
        switch source {
        case .routine: (String(localized: "Routine"), "alarm")
        case .webhook: (String(localized: "Webhook"), "point.3.connected.trianglepath.dotted")
        case .automation: (String(localized: "Automation"), "gearshape.2")
        }
    }

    @Environment(\.widgetHost) private var widgetHost
    @Environment(\.listenContext) private var listenContext
    private var listen: ListenPlayer { .shared }

    private var deliveryWidgets: Bool {
        WidgetSettings.rendersDeliveryBlocks(pluginPresent: widgetHost?.store.isAvailable == true)
    }

    private var hasWidgets: Bool { ReplyBody.hasWidgets(entry.text, inlineWidgets: deliveryWidgets, typedAsText: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TagLabel(title: tag.title, symbol: tag.symbol, style: .ink)
                Group {
                    if let sourceName = source.name {
                        if let openSource {
                            Button(action: openSource) {
                                HStack(spacing: 3) {
                                    Text(sourceName)
                                    Image(systemName: "chevron.right")
                                        .font(Self.timeFont.weight(.semibold))
                                        .foregroundStyle(Theme.tertiaryText)
                                        .accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(Text("Routine \(sourceName)"))
                            .accessibilityHint("Opens it in Routines")
                        } else {
                            Text(sourceName)
                        }
                    } else {
                        // No name to show: the time and Listen still sit at the end.
                        Color.clear.frame(height: 1)
                    }
                }
                .font(Self.nameFont)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if let date = entry.timestamp {
                    Text(date, format: .dateTime.hour().minute())
                        .font(Self.timeFont)
                        .foregroundStyle(Theme.tertiaryText)
                }
                if let reading {
                    let isReading = listen.isReading(reading.id)
                    Button {
                        listen.toggle(reading)
                    } label: {
                        Image(systemName: isReading ? "stop.circle" : "speaker.wave.2")
                            .font(Self.timeFont.weight(.semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 28, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isReading ? "Stop Listening" : "Listen")
                }
            }
            .frame(minHeight: 20)
            if !entry.text.isEmpty {
                // Blocks the widgets plugin wrote into a delivery draw as widgets (`docs/widgets.md` §2).
                ReplyBody(text: entry.text, inlineWidgets: deliveryWidgets, typedAsText: true)
                    .environment(\.markdownBodyFont, Theme.Typography.compactMessage)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .contextMenu {
            Button("Copy", systemImage: "doc.on.doc") { Pasteboard.copy(ReplySplitter.readableText(entry.text, typedAsText: true)) }
            if let reading {
                if listen.isReading(reading.id) {
                    Button("Stop Listening", systemImage: "stop.circle") { listen.stop() }
                } else {
                    Button("Listen", systemImage: "speaker.wave.2") { listen.play(reading) }
                }
            }
        }
        .accessibilityElement(children: hasWidgets || openSource != nil ? .contain : .ignore)
        .accessibilityLabel(Text("\([tag.title, source.name].compactMap(\.self).joined(separator: " ")): \(BotMentions.stripMarkdown(ReplySplitter.readableText(entry.text, typedAsText: true)))"))
    }

    /// The delivery to read aloud: its words, each widget as its own, a stack as a brief.
    private var reading: ListenPlayer.Reading? {
        guard var context = listenContext, !entry.text.isEmpty else { return nil }
        let store = widgetHost?.store
        let words = SpokenWidgets.words(of: entry.text, inlineWidgets: deliveryWidgets, typedAsText: true) { store?.payload($0) }
        guard !words.text.isEmpty else { return nil }
        context.title = name
        return ListenPlayer.Reading(id: entry.id, text: words.text, context: context, isPrivate: words.isPrivate)
    }

    // subheadline / footnote on iOS; the Mac's scale is a size up from its tiny text styles.
    #if os(macOS)
    private static let nameFont = Font.system(size: 12, weight: .semibold)
    private static let timeFont = Font.system(size: 11)
    #else
    private static let nameFont = Font.subheadline.weight(.semibold)
    private static let timeFont = Font.footnote
    #endif
}

/// Shown in Bots mode before a Bot is picked: everyone, as faces.
/// Bots mode's home: every Bot as a tile, pinned first, with what each is up to
/// (Elyx `screens/iphone/bots-home.elyx`, `macBots`; tiles are `Bots.botTile`).
struct BotsHomeView: View {
    let roster: BotRoster
    @Bindable var workspace: BotWorkspace

    @State private var appeared = false
    @State private var arrivalStore = PairingArrivalStore.shared
    @State private var visibleBotIDs: Set<String> = []
    @State private var arrivalEvalTask: Task<Void, Never>?
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(WindowRouter.self) private var router: WindowRouter?
    /// A narrow Mac window halves the margins, so two tiles still share a row (`docs/chat.md` §4).
    @Environment(\.windowIsNarrow) private var windowIsNarrow

    private var columns: [GridItem] {
        #if os(macOS)
        [GridItem(.adaptive(minimum: 200, maximum: 240), spacing: 16, alignment: .top)]
        #else
        // At the accessibility sizes two tiles side by side leave a name a few letters wide, so
        // each Bot gets the whole row (`docs/bots-groups-skills.md` §1.2).
        if dynamicTypeSize.isAccessibilitySize {
            [GridItem(.flexible(), spacing: 12, alignment: .top)]
        } else {
            [GridItem(.adaptive(minimum: 158, maximum: 240), spacing: 12, alignment: .top)]
        }
        #endif
    }

    /// Before the first list: what the connection is doing, not a spinner that never says it gave up.
    @ViewBuilder
    private var notLoaded: some View {
        switch roster.state {
        case .connecting, .idle, .online:
            if roster.isBusy {
                // Slow, not gone: the Mac is overloaded and its dashboard frozen for a while.
                SidebarState(
                    isLoading: true,
                    title: String(localized: "Connecting to your Bots…"),
                    message: String(localized: "\(workspace.bot.name) is busy. Your Bots show as soon as it answers.")
                )
            } else {
                SidebarState(isLoading: true, title: String(localized: "Connecting to your Bots…"))
            }
        case .signInRequired(let problem), .failed(let problem):
            // The page has nothing else to show: the whole card, what stopped Bot Mode, what
            // Hermes checked and its one fix (`docs/errors.md` §7.2).
            ProblemHost(problem: problem, make: { problem in
                roster.problemPresenter(for: problem) { action in
                    router?.perform(action, for: workspace, botMode: true)
                }
            }) { ProblemCard(presenter: $0, size: .screen) }
        }
    }

    var body: some View {
        ZStack {
            Theme.canvas.ignoresSafeArea()
            if !roster.hasLoaded {
                notLoaded
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            if let problem = roster.staleProblem {
                                BotRefreshLine(roster: roster, problem: problem)
                            }
                            header
                            // The sections the Bots are in, each over its own grid; they never fold
                            // here (`docs/bots-groups-skills.md` §1.2a).
                            let groups = roster.sections.groups(rooms: [GroupRoom](), bots: roster.visibleBots, meta: \.meta)
                            ForEach(Array(groups.enumerated()), id: \.element.section.foldKey) { place, group in
                                VStack(alignment: .leading, spacing: 8) {
                                    if group.section != .yourBots {
                                        sectionHeading(group)
                                    }
                                    grid(group.bots, from: groups[..<place].reduce(0) { $0 + $1.bots.count }, last: place == groups.count - 1)
                                }
                            }
                            if groups.isEmpty {
                                grid([], from: 0, last: true)
                            }
                        }
                        #if os(macOS)
                        .padding(.horizontal, windowIsNarrow ? 20 : 40)
                        .padding(.vertical, 28)
                        .padding(.bottom, arrivalStore.outcome(for: workspace.id) != .none ? 140 : 0)
                        .frame(maxWidth: 1000, alignment: .leading)
                        #else
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, arrivalStore.outcome(for: workspace.id) != .none ? 220 : 32)
                        .frame(maxWidth: 820, alignment: .leading)
                        #endif
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .overlay(alignment: .bottom) {
                        if arrivalStore.outcome(for: workspace.id) != .none {
                            PairingArrivalBotsOverlay(
                                workspace: workspace,
                                roster: roster,
                                store: arrivalStore,
                                scrollToBot: { botID, animated in
                                    arrivalStore.requestScrollToBot(botID, in: workspace.id, animated: animated)
                                }
                            )
                        }
                    }
                    .onChange(of: arrivalStore.scrollRequest) { _, request in
                        guard let request, request.gatewayID == workspace.id else { return }
                        if request.animated && !reduceMotion && !motionPaused && !PowerState.shared.isLowPower {
                            withAnimation(Theme.spring) {
                                scrollProxy.scrollTo(request.botID, anchor: .center)
                            }
                        } else {
                            scrollProxy.scrollTo(request.botID, anchor: .center)
                        }
                        arrivalStore.updateVisibleBots(visibleBotIDs.union([request.botID]), for: workspace.id)
                        arrivalStore.clearScrollRequest(request.id)
                    }
                    .onAppear {
                        appeared = true
                        arrivalStore.setBotsHomeVisible(true)
                        evaluateArrivalIfReady()
                    }
                    .onDisappear {
                        arrivalEvalTask?.cancel()
                        arrivalEvalTask = nil
                        arrivalStore.setBotsHomeVisible(false)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : Theme.spring, value: roster.visibleBots.map(\.name))
        .onChange(of: roster.hasLoaded) { _, loaded in
            if loaded { evaluateArrivalIfReady() }
        }
        .onChange(of: visibleBotIDs) {
            evaluateArrivalIfReady()
            arrivalStore.updateVisibleBots(visibleBotIDs, for: workspace.id)
        }
        .onChange(of: arrivalStore.pending?.gatewayID) {
            evaluateArrivalIfReady()
        }
        .onChange(of: app.setupGatewayID) { _, setupID in
            if setupID == nil { evaluateArrivalIfReady() }
        }
        #if os(iOS)
        .sensoryFeedback(.success, trigger: arrivalStore.hapticTrigger)
        #endif
        .navigationTitle("Bots")
        #if os(iOS)
        .toolbarTitleDisplayMode(.large)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    roster.isCreatingBot = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("New Bot")
                .help("New Bot (⇧⌘N)")
                .disabled(!roster.isConnected)
            }
        }
    }

    /// One section's tiles; New Bot closes the last grid. `start` keeps the tiles' arrival in
    /// one sequence down the page.
    private func grid(_ bots: [BotProfile], from start: Int, last: Bool) -> some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(Array(bots.enumerated()), id: \.element.id) { offset, bot in
                let index = start + offset
                let isHighlighted = arrivalStore.isHighlighted(bot.id, in: workspace.id)
                let showsAura = arrivalStore.showsAuraPulse(for: bot.id, in: workspace.id)
                Button {
                    if arrivalStore.outcome(for: workspace.id) != .none {
                        arrivalStore.skip(gatewayID: workspace.id)
                    }
                    workspace.selection = .bot(bot.name)
                } label: {
                    BotTile(
                        roster: roster,
                        bot: bot,
                        isArrivalHighlighted: isHighlighted,
                        showsArrivalAura: showsAura,
                        onAuraSettled: { arrivalStore.settleEncore() }
                    )
                }
                .id(bot.id)
                .buttonStyle(PressableStyle())
                .contextMenu { BotActions(roster: roster, bot: bot) }
                .onScrollVisibilityChange(threshold: 0.25) { isVisible in
                    if isVisible {
                        if !visibleBotIDs.contains(bot.id) { visibleBotIDs.insert(bot.id) }
                    } else if visibleBotIDs.contains(bot.id) {
                        visibleBotIDs.remove(bot.id)
                    }
                }
                .opacity(appeared || reduceMotion ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 14)
                .animation(reduceMotion ? nil : .spring(response: 0.5, dampingFraction: 0.78).delay(Double(index) * 0.045), value: appeared)
            }
            if last {
                Button {
                    roster.isCreatingBot = true
                } label: {
                    NewBotTile()
                }
                .buttonStyle(PressableStyle())
                .disabled(!roster.isConnected)
            }
        }
    }

    /// "Work · 2" over a section's tiles (`rosterGridHeading`).
    private func sectionHeading(_ group: RosterGroup<BotProfile, GroupRoom>) -> some View {
        var count = AttributedString(" · \(group.count)")
        count.foregroundColor = Theme.tertiaryText
        return Text(AttributedString(group.section.title) + count)
            .font(.subheadline)
            .foregroundStyle(Theme.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 10)
            .padding(.horizontal, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: "\(group.section.title), \(RosterSectionHeading.spokenCount(group.section, group.count))"))
            .accessibilityAddTraits(.isHeader)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The iPhone and iPad title is the navigation bar's large "Bots".
            #if os(macOS)
            Text("Bots")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(Theme.primaryText)
                .accessibilityAddTraits(.isHeader)
            #endif
            Text("Each Bot has its own memory, one chat that never resets, and routines that run on a schedule.")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
    }

    /// Evaluates a pending first-pairing arrival once Setup has closed and the real roster has
    /// loaded, passing the live visible tile IDs so offscreen Bots use the named banner.
    private func evaluateArrivalIfReady() {
        guard app.setupGatewayID == nil, roster.hasLoaded,
              let pending = arrivalStore.pending, pending.gatewayID == workspace.id
        else { return }
        let discovered = roster.visibleBots.map(PairingBotArrival.Bot.init)
        if !discovered.isEmpty && visibleBotIDs.isEmpty {
            // Wait briefly for LazyVGrid's initial `.onScrollVisibilityChange` callback so a
            // newly paired visible Bot isn't misclassified as offscreen on frame 0.
            guard arrivalEvalTask == nil else { return }
            arrivalEvalTask = Task {
                try? await Task.sleep(for: .milliseconds(120))
                arrivalEvalTask = nil
                guard !Task.isCancelled else { return }
                commitPendingArrival()
            }
            return
        }
        arrivalEvalTask?.cancel()
        arrivalEvalTask = nil
        commitPendingArrival()
    }

    private func commitPendingArrival() {
        guard app.setupGatewayID == nil, roster.hasLoaded,
              let pending = arrivalStore.pending, pending.gatewayID == workspace.id
        else { return }
        let discovered = roster.visibleBots.map(PairingBotArrival.Bot.init)
        arrivalStore.evaluatePending(
            for: workspace,
            discoveredBots: discovered,
            visibleBotIDs: visibleBotIDs,
            reduceMotion: reduceMotion,
            lowPowerMode: PowerState.shared.isLowPower,
            pausesDecorativeMotion: motionPaused
        )
    }
}

/// A Bot on the home grid: face, name, @handle, role, and a line on what it's doing.
private struct BotTile: View {
    let roster: BotRoster
    let bot: BotProfile
    var isArrivalHighlighted = false
    var showsArrivalAura = false
    var onAuraSettled: () -> Void = {}

    @State private var isHovered = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .footnote) private var pinSize: CGFloat = 11

    private var isUnread: Bool { roster.isUnread(bot.name) }
    /// At the accessibility sizes a tile has the row to itself, so its words wrap instead of
    /// stopping a few letters in.
    private var wraps: Bool { dynamicTypeSize.isAccessibilitySize }

    private var mood: BotMood {
        let mood = roster.faceMood(for: bot.name)
        return mood == .idle && isHovered ? .listening : mood
    }

    /// Working, new, active or quiet: the dot's colour and the line beside it.
    private func status(for bot: BotProfile) -> (color: Color, text: String) {
        if roster.isBusy(bot.name) {
            let detail = roster.workingStatus(bot.name)
            return (Theme.warning, detail.map { String(localized: "Working: \($0)") } ?? String(localized: "Working"))
        }
        if isUnread, let preview = bot.preview {
            return (Theme.success, String(localized: "New: \(preview)"))
        }
        if roster.isActive(bot.name) {
            return (Theme.success, String(localized: "Active now"))
        }
        if let date = roster.rowTime(for: bot) {
            return (Theme.tertiaryText, String(localized: "Last active \(Formatting.relativePhrase(date))"))
        }
        return (Theme.tertiaryText, String(localized: "Say hi to start"))
    }

    var body: some View {
        let bot = roster.botSlot(bot.name).profile ?? bot
        #if DEBUG
        let _ = BotRenderProbe.noteTile(bot.name)
        #endif
        let status = status(for: bot)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                BotFace(appearance: roster.appearance(for: bot), size: 56, mood: mood, boopable: true)
                    .equatable()
                    .background {
                        if showsArrivalAura {
                            PairingArrivalAuraPulse(
                                size: 68,
                                playsPulse: true,
                                showsBaseStage: false,
                                onSettled: onAuraSettled
                            )
                        }
                    }
                Spacer(minLength: 4)
                HStack(spacing: 6) {
                    if bot.meta.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: pinSize, weight: .semibold))
                            .foregroundStyle(Theme.tertiaryText)
                            .accessibilityHidden(true)
                    }
                    if isUnread {
                        Circle()
                            .fill(Theme.ink)
                            .frame(width: 10, height: 10)
                            .transition(.scale(scale: 0.2).combined(with: .opacity))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(bot.title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(wraps ? nil : 1)
                Text("@\(bot.mentionTag)")
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(wraps ? nil : 1)
                // Two lines kept for the role on every tile, so a row of tiles lines up. A tile
                // alone on its row has nothing to line up with.
                Text(bot.role ?? "")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(wraps ? 12 : 2, reservesSpace: !wraps)
                    .padding(.top, 2)
            }
            HStack(spacing: 6) {
                StatusDot(color: status.color)
                Text(status.text)
                    .font(.footnote)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(wraps ? 3 : 1)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHovered ? Theme.surfaceRaised : Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(isArrivalHighlighted ? Theme.ink : Theme.hairline, lineWidth: isArrivalHighlighted ? 1.5 : 0.5)
        )
        .accessibilityIdentifier("bots.tile.\(bot.id)")
        .onHover { hovering in
            withAnimation(Theme.snappy) { isHovered = hovering }
        }
        #if os(iOS)
        .hoverEffect(.lift)
        #endif
        .animation(.spring(response: 0.35, dampingFraction: 0.6), value: isUnread)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text([bot.title, isUnread ? String(localized: "Unread") : nil, bot.meta.isPinned ? String(localized: "Pinned") : nil, bot.role, status.text].compactMap(\.self).joined(separator: ", ")))
    }
}

/// The last tile on the grid: a dashed outline that makes a new Bot.
private struct NewBotTile: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "plus")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Theme.primaryText)
                .frame(width: 48, height: 48)
                .background(Theme.surface, in: Circle())
            Text("New Bot")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
            Text("A name, a face and its own chat")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.hairline, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
        )
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// The roster's Bots matching an `@word` being typed, for the composer's menu (`composerMention`).
enum MentionSuggestions {
    static func matches(_ query: String, roster: BotRoster, excluding activeBot: String?) -> [BotProfile] {
        roster.visibleBots.filter { bot in
            guard bot.name != activeBot else { return false }
            guard !query.isEmpty else { return true }
            return bot.mentionTag.hasPrefix(query) || bot.handle.hasPrefix(query)
                || bot.title.lowercased().split(separator: " ").contains { $0.hasPrefix(query) }
        }
        .prefix(6)
        .map { $0 }
    }
}

extension ConversationModel {
    /// The Bot face for this chat (`docs/bot-faces.md` §5.1): asleep offline or once the gateway
    /// rests the chat, thinking and working with the turn (here, or answering another Bot
    /// elsewhere), listening while the person types or dictates.
    func faceMood(isOnline: Bool) -> BotMood {
        if !isOnline { return .sleeping }
        // Answering another Bot in Hermes's one-shot process, even when the gateway rested this chat.
        if runsElsewhere, !isWorking { return .working }
        if isResting && !isWorking { return .sleeping }
        if turnMood != .idle { return turnMood }
        return hasDraftText || isDictating ? .listening : .idle
    }
}

/// The Bot's chats from its title (`docs/bots-groups-skills.md` §1.2b): the Bot Chat, the four
/// newest other chats, New Chat and, past four, All Chats, which opens the Bots list with this
/// Bot unfolded. Edit Bot… stays here, where tapping the title used to take it.
struct BotChatMenu: View {
    let roster: BotRoster
    let botName: String
    /// The chat on screen: nil for the Bot Chat, "" for a new chat, otherwise its id.
    let current: String?

    var body: some View {
        let chats = roster.chats(of: botName)
        let menu = BotChats.menuRows(chats)
        Toggle(isOn: Binding(get: { current == nil }, set: { _ in open(.bot(botName)) })) {
            Text("Bot Chat")
        }
        ForEach(menu.rows) { chat in
            Toggle(isOn: Binding(get: { current == chat.id }, set: { _ in open(.botChat(botName, chat.id)) })) {
                Text(chat.displayTitle)
            }
        }
        Divider()
        newChat
        if menu.showsAll {
            Button("All Chats", systemImage: "list.bullet") {
                roster.workspace?.showAllChats(of: botName)
            }
        }
        Divider()
        Button("Edit Bot…", systemImage: "slider.horizontal.3") {
            roster.editingBot = botName
        }
    }

    @ViewBuilder
    private var newChat: some View {
        let unsupported = roster.chatsSupport == .unsupported
        Button {
            roster.workspace?.startChat(with: botName)
        } label: {
            Label {
                Text("New Chat")
                if unsupported, let gateway = roster.workspace?.bot.name {
                    Text("New chats need a newer Hermes on \(gateway).")
                }
            } icon: {
                Image(systemName: "square.and.pencil")
            }
        }
        .disabled(unsupported)
    }

    private func open(_ item: SidebarItem) {
        roster.workspace?.pick(item)
    }
}

/// Rename and Delete for a Bot's other chats, wherever they were asked for (a row's menu, the
/// chat's •••). Delete is refused while the chat runs anywhere (`session.delete`'s 4023).
struct BotChatPrompts: ViewModifier {
    let roster: BotRoster

    @State private var renameText = ""
    @State private var error: HermesError?

    func body(content: Content) -> some View {
        @Bindable var roster = roster
        content
            .alert("Rename Chat", isPresented: Binding(
                get: { roster.renamingChat != nil },
                set: { if !$0 { roster.renamingChat = nil } }
            ), presenting: roster.renamingChat) { ref in
                TextField("Title", text: $renameText)
                Button("Cancel", role: .cancel) {}
                Button("Rename") { rename(ref) }
                    .keyboardShortcut(.defaultAction)
            }
            .onChange(of: roster.renamingChat) { renameText = roster.renamingChat?.title ?? "" }
            .alert(
                roster.deletingChat.map { String(localized: "Delete “\($0.title)”?") } ?? "",
                isPresented: Binding(get: { roster.deletingChat != nil }, set: { if !$0 { roster.deletingChat = nil } }),
                presenting: roster.deletingChat
            ) { ref in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { delete(ref) }
            } message: { _ in
                Text("The chat is removed from Hermes on every device. Bot Chat and the Bot's memory stay.")
            }
            .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } }), presenting: error) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.errorDescription ?? "")
            }
    }

    private func rename(_ ref: BotChatRef) {
        let title = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != ref.title else { return }
        Task {
            do {
                try await roster.renameChat(ref.bot, id: ref.id, to: title)
            } catch {
                self.error = HermesError.botMode(error)
            }
        }
    }

    private func delete(_ ref: BotChatRef) {
        Task {
            do {
                try await roster.deleteChat(ref.bot, id: ref.id)
            } catch let rpc as GatewayRPCError where rpc.code == 4023 {
                self.error = .server(status: 0, code: nil, message: String(localized: "Stop the chat to delete it."))
            } catch {
                self.error = HermesError.botMode(error)
            }
        }
    }
}
