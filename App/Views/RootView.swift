import HermesKit
import HermesPush
import SwiftUI
#if os(iOS)
import UIKit
import UniformTypeIdentifiers
#endif
#if DEBUG
import os
#endif

/// Onboarding until a gateway exists, then the main interface.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.appearsActive) private var appearsActive
    #if os(iOS) && HERMES_PUSH
    /// The quick action this window was launched or woken with.
    @EnvironmentObject private var quickActionScene: BotQuickActionSceneDelegate
    #endif
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @AppStorage(PreferenceKey.appearance) private var appearance = AppearancePreference.system
    /// This window's sheets.
    @State private var router = WindowRouter()
    /// The gateway this window showed, so it comes back on it (`docs/connecting-and-voice.md` §8).
    @SceneStorage("window.gateway") private var storedGateway: String?
    /// The Mac window is minimized: off screen, though its scene phase never reaches background.
    @State private var isMinimized = false
    #if os(iOS)
    /// Where this window's sheets open: beside the iPhone Duo's fold in book, the trailing half.
    @State private var sheetPlacement = FoldLayout.SheetPlacement.automatic
    #endif

    /// This window's gateway: its own once the window is open, until then the one it restores.
    private var gatewayID: UUID? {
        app.gatewayID(in: router.windowID) ?? app.restoredGateway(storedGateway)
    }

    private var windowWorkspace: BotWorkspace? {
        gatewayID.flatMap { app.workspaces[$0] }
    }

    var body: some View {
        #if DEBUG
        let _ = LaunchTrace.body("RootView") { Self._printChanges() }
        #endif
        Group {
            if let workspace = windowWorkspace {
                MainView(workspace: workspace)
                    .equatable()
                    #if os(iOS)
                    .id(workspace.id)
                    #endif
                    // The Mac window keeps its split view, toolbar and chat from one gateway to
                    // the next: building and laying those out again was most of a switch's long
                    // frame. What is a gateway's own carries its id inside (`MainView`,
                    // `docs/chat.md` §3c).
                    .task(id: workspace.id) {
                        workspace.keepConnected()
                        if !workspace.connection.isOnline {
                            await workspace.connect()
                        }
                        workspace.settleLaunchSelection()
                        #if DEBUG
                        if let session = app.takeLaunchSession() {
                            workspace.openAtLaunch(.session(session))
                        }
                        // `-HERMES_OPEN tasks|skills|bot:<name>` opens a page (screenshots).
                        switch UserDefaults.standard.string(forKey: "HERMES_OPEN") {
                        case "tasks": workspace.selection = .tasks
                        case "skills": workspace.selection = .skills
                        case "learned":
                            // With `-HERMES_LEARNED map|tidying|skill:<id>|select:<id>`.
                            workspace.selection = .skills
                            workspace.showsLearned = true
                        case "bots":
                            workspace.sidebarMode = .bots
                            workspace.selection = nil
                        case "new-bot":
                            workspace.sidebarMode = .bots
                            for _ in 0..<40 where workspace.roster?.isConnected != true {
                                try? await Task.sleep(for: .milliseconds(250))
                            }
                            workspace.roster?.isCreatingBot = true
                        case let page? where page.hasPrefix("bot:"):
                            workspace.sidebarMode = .bots
                            workspace.openAtLaunch(.bot(String(page.dropFirst(4))))
                        case let page? where page.hasPrefix("botchat:"):
                            // `-HERMES_OPEN botchat:<bot>:<chat id>` opens one of a Bot's other
                            // chats; `botchat:<bot>:new` opens New Chat (docs/bots-groups-skills.md §1.2b).
                            workspace.sidebarMode = .bots
                            let parts = page.dropFirst(8).split(separator: ":", maxSplits: 1).map(String.init)
                            if parts.count == 2 {
                                for _ in 0..<40 where workspace.roster?.isConnected != true {
                                    try? await Task.sleep(for: .milliseconds(250))
                                }
                                if parts[1] == "new" {
                                    workspace.startChat(with: parts[0])
                                } else {
                                    workspace.pick(.botChat(parts[0], parts[1]))
                                }
                            }
                        case let page? where page.hasPrefix("group:"):
                            workspace.sidebarMode = .bots
                            let id = String(page.dropFirst(6))
                            workspace.selection = .group(id)
                            // `-HERMES_GROUP_SEND <text>` posts in it once it loads.
                            if let text = LaunchFlags.take("HERMES_GROUP_SEND") {
                                for _ in 0..<40 where workspace.roster?.groupRooms.chat(for: id) == nil {
                                    try? await Task.sleep(for: .milliseconds(250))
                                }
                                if let chat = workspace.roster?.groupRooms.chat(for: id) {
                                    try? await Task.sleep(for: .seconds(1))
                                    chat.draft = text
                                    chat.send()
                                }
                            }
                        case "projects":
                            workspace.sidebarMode = .chats
                            workspace.selection = .allProjects
                        case let page? where page.hasPrefix("board:"):
                            // `-HERMES_OPEN board:<project id>` (and `-HERMES_BOARD_CARD <card id>`,
                            // `-HERMES_BOARD_COLUMN <column>`, `-HERMES_BOARD_SHEET new|assign|reopen|watch`).
                            workspace.sidebarMode = .chats
                            let projectID = String(page.dropFirst(6))
                            workspace.selection = .board(projectID)
                            await openDebugBoard(workspace.board(for: projectID))
                        case let page? where page.hasPrefix("project:"):
                            // `-HERMES_OPEN project:<id>` (and `-HERMES_PROJECT_LANE <lane id>`).
                            workspace.sidebarMode = .chats
                            workspace.projects.focusLane = UserDefaults.standard.string(forKey: "HERMES_PROJECT_LANE")
                            if let expand = UserDefaults.standard.string(forKey: "HERMES_PROJECT_EXPAND") {
                                workspace.projects.expandedIDs.insert(expand)
                            }
                            workspace.selection = .project(String(page.dropFirst(8)))
                        case let page? where page.hasPrefix("chat:"):
                            // `-HERMES_OPEN chat:<session id>`, with `-HERMES_CHECKPOINTS` for its checkpoints.
                            workspace.sidebarMode = .chats
                            let id = String(page.dropFirst(5))
                            for _ in 0..<40 where workspace.sessions.isEmpty {
                                try? await Task.sleep(for: .milliseconds(250))
                            }
                            workspace.open(workspace.session(forKey: id) ?? .opened(id: id))
                            await openDebugCheckpoints(in: workspace)
                            await openDebugDeepReturn(in: workspace)
                        case let page? where page.hasPrefix("project-chat:"):
                            workspace.sidebarMode = .chats
                            for _ in 0..<40 where !workspace.projects.isAvailable {
                                try? await Task.sleep(for: .milliseconds(250))
                            }
                            workspace.startNewChat(inProject: String(page.dropFirst(13)))
                        default: break
                        }
                        // `-HERMES_BOT_CHATS_OPEN <bot>` shows that Bot's other chats open in the Bots list.
                        if let bot = UserDefaults.standard.string(forKey: "HERMES_BOT_CHATS_OPEN") {
                            workspace.roster?.chatFolds.setOpen(bot, true)
                        }
                        // What the flags opened settles like a restored selection.
                        workspace.settleLaunchSelection()
                        await openProjectSheet(in: workspace)
                        await sendDebugMessage(in: workspace)
                        await openDebugHelpers(in: workspace)
                        // `-HERMES_SEARCH <text>` types it in the chats search (screenshots).
                        // Once per launch (`LaunchFlags`), as this runs again for each window.
                        if let text = LaunchFlags.take("HERMES_SEARCH") {
                            for _ in 0..<40 where workspace.roster?.isConnected != true {
                                try? await Task.sleep(for: .milliseconds(250))
                            }
                            // `-HERMES_SEARCH_AFTER <s>`: once launch has settled, to time a search alone.
                            let after = UserDefaults.standard.double(forKey: "HERMES_SEARCH_AFTER")
                            if after > 0 { try? await Task.sleep(for: .seconds(after)) }
                            workspace.sidebarMode = .chats
                            workspace.searchText = text
                            // `-HERMES_SEARCH_OPEN YES` opens the first result, as a tap would.
                            if UserDefaults.standard.bool(forKey: "HERMES_SEARCH_OPEN") {
                                for _ in 0..<40 where workspace.search.hits.isEmpty {
                                    try? await Task.sleep(for: .milliseconds(250))
                                }
                                if let hit = workspace.search.hits.first { workspace.open(hit) }
                            }
                        }
                        #endif
                    }
            } else {
                #if os(iOS)
                WelcomeTourView()
                #else
                MacWelcomeView()
                #endif
            }
        }
        #if os(iOS)
        // On the window, not `.preferredColorScheme`: the app switcher's picture follows it then.
        .background(WindowAppearance(style: appearance.interfaceStyle))
        #else
        .preferredColorScheme(appearance.colorScheme)
        .background(WindowMiniaturizeProbe { minimized in
            isMinimized = minimized
            app.window(router.windowID, isVisible: !minimized)
        })
        #endif
        // Each window keeps its own gateway; the one in front is the last used, and every one on
        // screen keeps connected (`docs/connecting-and-voice.md` §8). A window opens visible: its
        // scene phase still reads background while it appears, which would stop and restart its
        // gateway for nothing.
        .onAppear {
            app.windowOpened(router.windowID, showing: app.restoredGateway(storedGateway))
            if appearsActive { app.windowBecameActive(router.windowID) }
        }
        .onDisappear { app.windowClosed(router.windowID) }
        .onChange(of: appearsActive) { _, active in
            if active { app.windowBecameActive(router.windowID) }
        }
        .onChange(of: gatewayID, initial: true) { _, id in
            storedGateway = id?.uuidString
        }
        // The Mac restores a window's saved state after it appears: a stored gateway this window
        // didn't write is the one it showed before. A window switched since it opened keeps its own.
        .onChange(of: storedGateway) { _, stored in
            guard let stored, stored != gatewayID?.uuidString else { return }
            app.windowRestored(router.windowID, showing: stored)
            storedGateway = gatewayID?.uuidString
        }
        .onChange(of: scenePhase) { _, phase in
            app.window(router.windowID, isVisible: phase != .background && !isMinimized)
            if phase == .active { app.didBecomeActive() }
        }
        #if os(iOS)
        .modifier(FoldSheetReading(placement: $sheetPlacement))
        #endif
        .sheet(item: $router.sheet, onDismiss: router.sheetDidDismiss) { sheet in
            sheetContent(sheet)
                #if os(iOS)
                .modifier(FoldSheetPlacement(placement: sheetPlacement))
                #endif
        }
        .modifier(SetupPresentation())
        .modifier(WhatsNewPresentation())
        .modifier(AppPluginsPresentation())
        // A call, wherever it was started (`docs/voice.md` §4): over everything, kept across chats.
        .modifier(TalkPresentation())
        // Hey Hermes (`docs/voice.md` §4.6) follows the gateway: listening on the one in use while
        // its Bot Mode is connected, asked again after a reconnect.
        .task(id: HeyHermesTrigger(workspace: app.currentWorkspace?.id, connected: app.currentWorkspace?.roster?.isConnected == true)) {
            HeyHermes.shared.update(workspace: app.currentWorkspace, retry: true)
        }
        .modifier(TalkEntry())
        .alert(
            "Couldn't Save",
            isPresented: Binding(get: { app.storageError != nil }, set: { if !$0 { app.storageError = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.storageError ?? "")
        }
        // A Mark as Unread Hermes didn't take, from any list that offers it (`docs/errors.md`
        // §14.6 `inbox.sync`).
        .alert(
            app.currentWorkspace?.unread.refusal?.title ?? "",
            isPresented: Binding(
                get: { app.currentWorkspace?.unread.refusal != nil },
                set: { if !$0 { app.currentWorkspace?.unread.refusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.currentWorkspace?.unread.refusal?.message ?? "")
        }
        .onOpenURL { url in
            #if os(iOS) && HERMES_PUSH
            if let target = BotWidget.Target(chatURL: url, acceptedSchemes: PairingLink.acceptedSchemes) {
                quickActionScene.request = BotShortcutRequest(
                    target: .init(gatewayID: target.gatewayID, profile: target.profile), fromWidget: true)
                return
            }
            #endif
            if !openShareLink(url), !openChatLink(url), !openBoardLink(url) { router.open(url) }
        }
        #if os(iOS) && HERMES_PUSH
        .task(id: quickActionScene.request) { await openBotShortcut(quickActionScene.request) }
        .task(id: TalkCenter.shared.widgetRequest) {
            guard let target = TalkCenter.shared.widgetRequest else { return }
            TalkCenter.shared.widgetRequest = nil
            guard app.workspaces[target.gatewayID] != nil else { return }
            app.select(target.gatewayID, in: router.windowID)
            guard app.currentWorkspace?.id == target.gatewayID else { return }
            TalkCenter.shared.requestWidget(target)
        }
        #endif
        #if os(iOS)
        .modifier(WindowNoticeOverlay(notice: $router.windowNotice))
        #endif
        #if os(macOS)
        // Settings → Apps & Tools opens in the Settings window, with a plugin link's review there
        // (`docs/connections.md` §2).
        .onChange(of: router.settingsWindowRequest) {
            if let name = router.pluginInstallRequest {
                router.pluginInstallRequest = nil
                app.currentWorkspace?.appsAndTools.installRequest = name
            }
            openSettings()
        }
        #endif
        #if DEBUG
        .task { openDebugSheet() }
        .motionProbe()
        #if os(iOS)
        .task { fillDebugPasteboard() }
        // `-HERMES_NEW_WINDOW YES`: New Window after 3 s, as ⌥⌘N runs it (screenshots). Once per
        // launch (`LaunchFlags`), so a window it opens doesn't ask again.
        .task {
            guard LaunchFlags.takeSwitch("HERMES_NEW_WINDOW") else { return }
            try? await Task.sleep(for: .seconds(3))
            // Whether the New Window command shows on this device (`HermesCommands`).
            Self.debugLogger.notice("New Window command shown: \(UIApplication.shared.supportsMultipleScenes)")
            WindowRouter.requestNewWindow(noticeIn: router)
        }
        #endif
        #if os(macOS)
        // `-HERMES_APPS_TOOLS …` / `-HERMES_MEMORY …` / `-HERMES_SETTINGS_SETUP …` /
        // `-HERMES_PASSWORDS …`: the Settings window on that tab (screenshots).
        .task {
            guard DebugFlags.appsAndTools != nil || DebugFlags.memory != nil || DebugFlags.setup != nil || DebugFlags.passwords != nil || DebugFlags.browser != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            openSettings()
        }
        // `-HERMES_MAC_DRIVE "…"`: presses and keys from inside, for checks off-Space. Once per
        // launch (`LaunchFlags`): a new window doesn't run the steps again.
        .task {
            guard LaunchFlags.take("HERMES_MAC_DRIVE") != nil else { return }
            await MacDebugDriver.runIfAsked(router: router, app: app) { windowWorkspace }
        }
        #endif
        #endif
        #if os(macOS)
        // Tells the result routing which window this is, so ⌘[, ⌥⌘W, ⌘W and Esc act on the
        // active one and a detached tab can find its chat again (docs/inspector.md §2.10).
        .background {
            WindowReporting(router: router, app: app)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
        }
        .background {
            // ⌥⌘W is the system's Close All while the Option key is down; in this window's own
            // key equivalents it detaches the focused result tab instead, when there is one.
            Button("Detach Result Tab to New Window") {
                MacResultWindows.shared.perform(.detachResultTab, inspectorFocused: true)
            }
            .keyboardShortcut(ResultCommand.detachResultTab.combo.shortcut)
            .disabled(!MacResultWindows.shared.isAvailable(.detachResultTab, inspectorFocused: true))
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        #endif
        .focusedSceneValue(\.windowRouter, router)
        // Outermost, so sheets inherit them too.
        .environment(router)
        .pausesMotionWhenAway()
        #if HERMES_PUSH
        .pushPresentation()
        #endif
    }

    @ViewBuilder
    private func sheetContent(_ sheet: WindowSheet) -> some View {
        switch sheet {
        case .addGateway:
            NavigationStack {
                BotEditorView(mode: .add, onAdded: pairAfterAdding) { router.closeSheet() }
            }
            #if os(macOS)
            .frame(width: 520)
            .frame(minHeight: 420, idealHeight: 560)
            #endif
        case .editGateway(let bot):
            NavigationStack {
                BotEditorView(mode: .edit(bot)) { router.closeSheet() }
            }
            #if os(macOS)
            .frame(width: 520)
            .frame(minHeight: 420, idealHeight: 600)
            #endif
        case .settings:
            SettingsView()
                #if os(iOS)
                // Page-sized on iPad: Apps and Tools splits into two columns in landscape.
                .presentationSizing(.page)
                // Edit Gateway, pairing and the like, asked for from a Settings page, open over it.
                .sheet(item: $router.overSettings) { sheet in
                    AnyView(sheetContent(sheet))
                        .modifier(FoldSheetPlacement(placement: sheetPlacement))
                }
                #endif
        case .pairing(let botID):
            PairingSheet(botID: botID)
                #if os(iOS)
                .presentationDetents([.large])
                #endif
        case .connect(let link, let rightAway):
            PairingConnectView(link: link, connectsRightAway: rightAway, sizesSheet: true)
                #if os(macOS)
                .frame(width: 440)
                .frame(minHeight: 380, idealHeight: 520)
                #endif
        case .scanner:
            #if os(iOS)
            PairingScannerSheet()
            #else
            EmptyView()
            #endif
        case .quickOpen:
            if let workspace = windowWorkspace {
                QuickOpenView(workspace: workspace)
                    #if os(macOS)
                    .frame(width: 580, height: 440)
                    #else
                    .presentationDetents([.large])
                    #endif
            }
        }
    }

    /// `hermesapp://share?id=<uuid>` (the Share Extension, `docs/composer.md` §8.4): stages a share
    /// the person opened in Hermes from the share sheet in the chosen chat's composer, unsent.
    /// Carries only the staged share's UUID; an unknown id does nothing. `hermesapp://setup` is the
    /// sheet's Open Hermes when nothing is connected (§8.1): Settings (its own window on the Mac),
    /// or the app's own pairing when it has no gateway yet.
    private func openShareLink(_ url: URL) -> Bool {
        if ShareSetupLink.matches(url, acceptedSchemes: PairingLink.acceptedSchemes) {
            if !app.workspaces.isEmpty {
                #if os(iOS)
                router.sheet = .settings
                #else
                openSettings()
                #endif
            }
            return true
        }
        guard let link = ShareLink(url: url, acceptedSchemes: PairingLink.acceptedSchemes) else { return false }
        ShareInbox.shared.deliver(id: link.id, in: app, window: router.windowID)
        return true
    }

    /// `hermesapp://chat?gateway=<id>&session=<id>` (a Live Activity's tap, `docs/notifications.md`
    /// §4): opens that chat on that gateway, a Bot's own chat as its Bot Chat and its other chats in
    /// the Bot. Any app can send it, so it only shows a chat the app knows; an unknown gateway or
    /// chat lands on the chat list, or leaves a window on Bots where it is.
    private func openChatLink(_ url: URL) -> Bool {
        guard let link = ChatLink(url: url, acceptedSchemes: PairingLink.acceptedSchemes) else { return false }
        guard app.workspaces[link.gateway] != nil else {
            #if HERMES_PUSH
            if let windowWorkspace { PushCenter.shared.showUnknownLink(in: windowWorkspace) }
            #else
            windowWorkspace?.showChatList()
            #endif
            return true
        }
        app.select(link.gateway, in: router.windowID)
        guard let workspace = windowWorkspace else { return true }
        #if HERMES_PUSH
        PushCenter.shared.show(link, in: workspace)
        #else
        workspace.showChatList()
        #endif
        return true
    }

    #if os(iOS) && HERMES_PUSH
    /// "Message <Bot>" from the Home Screen (`docs/bots-groups-skills.md` §1.1): this window shows
    /// the shortcut's gateway, then that Bot's chat with the composer focused. It waits up to 5 s
    /// for the gateway's own Bot list, as a notification's tap does, then decides on what it
    /// knows. A Bot or gateway that's gone opens nothing.
    private func openBotShortcut(_ request: BotShortcutRequest?) async {
        guard let target = request?.target else { return }
        // A gateway another window shows, or none does, may not be connected yet: its Bot list is
        // asked for here, so the window only moves once the Bot is known to be there.
        app.workspaces[target.gatewayID]?.roster?.connectIfNeeded(quietly: true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var switched = false
        while !Task.isCancelled {
            let roster = app.workspaces[target.gatewayID]?.roster
            let route = BotMessageShortcut.route(
                target, gatewayExists: app.workspaces[target.gatewayID] != nil, windowGatewayID: gatewayID,
                bots: roster.flatMap { $0.hasLoaded ? $0.profiles.map(\.name) : nil },
                isLive: roster?.hasLiveList == true, gaveUpWaiting: ContinuousClock.now >= deadline)
            switch route {
            case .switchGateway(let id):
                // One switch only. If the window shows another gateway again, the person moved
                // it, so the shortcut is dropped.
                guard !switched else {
                    quickActionScene.request = nil
                    return
                }
                switched = true
                app.select(id, in: router.windowID)
            case .wait:
                break
            case .open(let profile):
                if request?.fromWidget == true, let workspace = windowWorkspace {
                    // The widget's Chat: the Bot Chat, which makes no session until a message
                    // is sent, and never one of the Bot's other chats (§1.1a).
                    workspace.sidebarMode = .bots
                    workspace.pick(.bot(profile))
                } else {
                    windowWorkspace?.messageBot(profile)
                }
                quickActionScene.request = nil
                return
            case .unavailable:
                if request?.fromWidget == true {
                    windowWorkspace?.sidebarMode = .bots
                    windowWorkspace?.selection = nil
                }
                quickActionScene.request = nil
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
    #endif

    /// A new gateway that other devices can reach goes straight to its pairing code on the Mac.
    /// `hermesapp://board/<project id>?card=<id>&gateway=<id>` (Copy Link, a card's push):
    /// opens the project's board on that gateway with the card open. A Board work Live Activity
    /// whose card has no project names its board instead (`board/?card=<id>&board=<slug>`).
    private func openBoardLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), PairingLink.acceptedSchemes.contains(scheme), url.host() == "board" else { return false }
        let projectID = url.pathComponents.dropFirst().first ?? ""
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let card = items.first(where: { $0.name == "card" })?.value
        let slug = items.first(where: { $0.name == "board" })?.value
        guard !projectID.isEmpty || (card != nil && slug != nil) else { return true }
        if let gateway = items.first(where: { $0.name == "gateway" })?.value.flatMap(UUID.init(uuidString:)), app.workspaces[gateway] != nil {
            app.select(gateway, in: router.windowID)
        }
        guard let workspace = windowWorkspace else { return true }
        if projectID.isEmpty, let card, let slug {
            // Found among the gateway's own boards, so nothing new is made here either.
            workspace.openCard(card, board: slug, projectID: nil)
            return true
        }
        // Any app or page can send this link, and opening a board makes it when it's missing: only
        // one of the gateway's own projects opens, once the list is in (security scan F37).
        Task {
            for _ in 0..<40 where workspace.projects?.hasLoaded != true {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard workspace.projects?.project(projectID) != nil else { return }
            workspace.sidebarMode = .chats
            workspace.selection = .board(projectID)
            if let card { workspace.board(for: projectID).openCardID = card }
        }
        return true
    }

    private func pairAfterAdding(_ bot: BotConfiguration) {
        #if os(macOS)
        if app.pairingLink(for: bot.id)?.isReachableFromOtherDevices == true {
            router.sheet = .pairing(bot.id)
            return
        }
        #endif
        router.closeSheet()
    }

    #if DEBUG
    #if os(iOS)
    /// `-HERMES_PASTEBOARD image:<path>|link:<path>|file:<path>` puts that file on the clipboard
    /// (paste checks: a simulator's clipboard only takes text from the command line). `link:` adds
    /// the picture's address as text, as a browser's Copy Image does; `file:` copies it as the Files
    /// app does.
    private func fillDebugPasteboard() {
        guard let value = UserDefaults.standard.string(forKey: "HERMES_PASTEBOARD"), let colon = value.firstIndex(of: ":") else { return }
        let url = URL(filePath: String(value[value.index(after: colon)...]))
        switch value[..<colon] {
        case "image":
            UIPasteboard.general.image = UIImage(contentsOfFile: url.path)
        case "link":
            guard let data = UIImage(contentsOfFile: url.path)?.pngData() else { return }
            UIPasteboard.general.items = [[UTType.png.identifier: data, UTType.utf8PlainText.identifier: "https://example.com/\(url.lastPathComponent)"]]
        case "file":
            guard let provider = NSItemProvider(contentsOf: url) else { return }
            provider.suggestedName = url.lastPathComponent
            UIPasteboard.general.setItemProviders([provider], localOnly: true, expirationDate: nil)
        default:
            break
        }
    }
    #endif

    /// `-HERMES_SEND <text>` sends a message in a new chat once connected (turn screenshots and
    /// flow tests without driving the keyboard). Waits for Bot Mode so it runs over the socket.
    /// The flags here act once per launch (`LaunchFlags`): this runs again for each window and
    /// each gateway switched to. They're all taken first, so a later run doesn't fall through
    /// from one that returned early to the next.
    private func sendDebugMessage(in workspace: BotWorkspace) async {
        let stuckAfter = LaunchFlags.takeSeconds("HERMES_STUCK_TURN")
        #if os(iOS)
        let cycle = LaunchFlags.take("HERMES_OPEN_CYCLE")
        let refreshAfter = LaunchFlags.takeSeconds("HERMES_REFRESH_AFTER")
        #endif
        let showChanges = LaunchFlags.takeSeconds("HERMES_SHOW_CHANGES")
        let sendHere = LaunchFlags.take("HERMES_SEND_HERE")
        let draftText = LaunchFlags.take("HERMES_DRAFT")
        let sendText = LaunchFlags.take("HERMES_SEND")
        let sendFirst = LaunchFlags.take("HERMES_SEND_FIRST")
        if let pins = LaunchFlags.take("HERMES_PINS") {
            Task { await seedDebugPins(pins, in: workspace) }
        }
        // `-HERMES_STUCK_TURN <s>`: that long after launch, the open chat holds as if it never heard
        // a turn end (`docs/chat.md` §4b): Send queues, and the chat settles from the gateway.
        if let stuckAfter {
            Task {
                try? await Task.sleep(for: .seconds(stuckAfter))
                workspace.currentConversation.holdAsIfATurnEndWasMissed()
            }
        }
        #if os(iOS)
        // `-HERMES_OPEN_CYCLE bot:ops,chat:<id>,…` opens each in turn (`-HERMES_OPEN_CYCLE_ROUNDS`
        // times, 3 by default), marking the frame log (`-HERMES_FRAME_LOG`) as each opens and 4 s
        // later: the main thread's work per open, without taps or accessibility queries.
        if let cycle {
            let rounds = UserDefaults.standard.integer(forKey: "HERMES_OPEN_CYCLE_ROUNDS")
            try? await Task.sleep(for: .seconds(8))
            for _ in 0..<(rounds > 0 ? rounds : 3) {
                for target in cycle.split(separator: ",").map(String.init) {
                    FrameMonitor.shared.mark("cycle: open \(target)")
                    if target.hasPrefix("bot:") {
                        workspace.sidebarMode = .bots
                        workspace.selection = .bot(String(target.dropFirst(4)))
                    } else if target.hasPrefix("chat:") {
                        workspace.sidebarMode = .chats
                        let id = String(target.dropFirst(5))
                        workspace.open(workspace.session(forKey: id) ?? .opened(id: id))
                    }
                    try? await Task.sleep(for: .seconds(4))
                    FrameMonitor.shared.mark("cycle: settled \(target)")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            return
        }
        // `-HERMES_REFRESH_AFTER <s>` runs the background refresh (`AppModel.refreshInBackground`,
        // what a `sync` push does too) that long after launch, without waiting for iOS to.
        if let refreshAfter {
            try? await Task.sleep(for: .seconds(refreshAfter))
            await app.refreshInBackground()
            return
        }
        #endif
        // `-HERMES_SHOW_CHANGES <s>`: that long after launch, the open chat's latest turn's changes
        // open as its Changes row opens them (the Inspector's tab, or the sheet; `docs/chat.md` §2).
        if let showChanges {
            Task {
                try? await Task.sleep(for: .seconds(showChanges))
                let conversation = workspace.currentConversation
                if let key = conversation.latestChangesKey { conversation.inspector.showChanges(turn: key) }
            }
        }
        // `-HERMES_SEND_HERE <text>` sends into the chat that's open, `-HERMES_SEND_HERE_AFTER <s>`
        // after launch (default 6), three times 20 s apart (send-animation checks), or
        // `-HERMES_SEND_HERE_ROUNDS <n>` times (1: once, as typed). `-HERMES_SEND_HERE_CHAT <id>`
        // sends into that chat instead, open or not (a reply landing below the row VoiceOver reads).
        if let text = sendHere {
            let after = UserDefaults.standard.double(forKey: "HERMES_SEND_HERE_AFTER")
            let rounds = UserDefaults.standard.integer(forKey: "HERMES_SEND_HERE_ROUNDS")
            let chat = UserDefaults.standard.string(forKey: "HERMES_SEND_HERE_CHAT").flatMap { $0.isEmpty ? nil : $0 }
            try? await Task.sleep(for: .seconds(after > 0 ? after : 6))
            for round in 1...max(1, rounds > 0 ? rounds : 3) {
                let conversation = chat.map { workspace.conversation(forKey: $0) } ?? workspace.currentConversation
                conversation.draft = rounds == 1 ? text : "\(text) (\(round))"
                #if DEBUG
                FrameMonitor.shared.mark("send-here: sending")
                #endif
                conversation.send()
                try? await Task.sleep(for: .seconds(20))
            }
            return
        }
        #if DEBUG
        // `-HERMES_LISTEN <text>` shows the mini player reading it, paused (`docs/voice.md` §3).
        if let text = UserDefaults.standard.string(forKey: "HERMES_LISTEN"), !text.isEmpty {
            let context = ListenContext(title: "Daily digest", speaker: "Research Buddy", appearance: BotAppearance(profile: "researcher"))
            ListenPlayer.shared.showPaused(.init(id: "debug-listen", text: text, context: context))
        }
        #endif
        // `-HERMES_DRAFT <text>` opens a new chat with the text typed but not sent.
        if let typed = draftText {
            for _ in 0..<40 where workspace.roster != nil && workspace.roster?.isConnected != true {
                try? await Task.sleep(for: .milliseconds(250))
            }
            workspace.sidebarMode = .chats
            workspace.startNewChat()
            workspace.draft?.loadSlashCatalog()
            try? await Task.sleep(for: .milliseconds(800))
            // The roster's Bots name the `@handles` that become pills.
            for _ in 0..<40 where workspace.roster?.visibleBots.isEmpty == true {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let draft = workspace.draft else { return }
            // `-HERMES_DRAFT_SKILLS a,b` fills the tray; "/goal …" opens command mode; known
            // `@handles` and `@file:` paths become pills.
            if let skills = UserDefaults.standard.string(forKey: "HERMES_DRAFT_SKILLS") {
                draft.skills = skills.split(separator: ",").map(String.init)
            }
            if let command = SlashCommands.parse(typed), let info = SlashCommands.known(command.name), CommandMode.takesArgument(info) {
                draft.draftCommand = info.name
                draft.draft = command.argument ?? ""
            } else {
                draft.draftReferences = draft.referenceVocabulary.references(in: typed)
                draft.draft = typed
            }
            return
        }
        guard let text = sendText else { return }
        for _ in 0..<40 where workspace.roster != nil && workspace.roster?.isConnected != true {
            try? await Task.sleep(for: .milliseconds(250))
        }
        // `-HERMES_SEND_AFTER <seconds>` sends in the chat already open (`-HERMES_OPEN bot:<name>`,
        // `-HERMES_OPEN_SESSION <id>`) once it has loaded and settled, instead of a new chat.
        if let delay = UserDefaults.standard.string(forKey: "HERMES_SEND_AFTER").flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(delay))
            let conversation = workspace.currentConversation
            await sendDebugFirst(sendFirst, in: conversation)
            conversation.draft = text
            conversation.send()
            await sendDebugFollowUp(in: conversation, workspace: workspace)
            return
        }
        workspace.sidebarMode = .chats
        workspace.startNewChat()
        guard let conversation = workspace.draft else { return }
        for _ in 0..<40 where workspace.roster?.visibleBots.isEmpty == true {
            try? await Task.sleep(for: .milliseconds(250))
        }
        conversation.loadSlashCatalog()
        try? await Task.sleep(for: .milliseconds(600))
        await sendDebugFirst(sendFirst, in: conversation)
        conversation.draft = text
        conversation.send()
        // `-HERMES_FOLLOWUP <text>` types a follow-up while the turn runs (`-HERMES_FOLLOWUP_MODE
        // steer|redirect|sendNext|askAside|background` picks the mode, `-HERMES_FOLLOWUP_SEND YES`
        // sends it, or `<seconds>` after typing it). Several follow-ups go one after another,
        // separated by `|`.
        await sendDebugFollowUp(in: conversation, workspace: workspace)
    }

    /// `-HERMES_PINS all,missing,offline,expired,access,open` (`docs/widgets.md` §4.1): for 90 s,
    /// `all` pins every widget the open chat shows that can be pinned, as it arrives; the state
    /// names add made-up pins in those states once the chat has a reply; `open` opens Pins once two
    /// are in. `-HERMES_PINS_JUMP <s>`: that long after launch, Jump to Source on the first updated pin,
    /// or else the first that can return to its reply.
    private func seedDebugPins(_ spec: String, in workspace: BotWorkspace) async {
        let parts = spec.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        let jumpAfter = LaunchFlags.takeSeconds("HERMES_PINS_JUMP")
        let start = ContinuousClock.now
        var added = false
        var opened = false
        var jumped = false
        while ContinuousClock.now - start < .seconds(90) {
            try? await Task.sleep(for: .seconds(1))
            let conversation = workspace.currentConversation
            guard let host = conversation.widgetHost else { continue }
            if parts.contains("all") { host.debugPinAll() }
            if !added { added = host.debugAddPins(parts) }
            if parts.contains("open"), !opened, host.chatPins.count >= 2 {
                conversation.inspector.openPins()
                opened = true
            }
            if let jumpAfter, !jumped, ContinuousClock.now - start >= .seconds(jumpAfter),
               let first = host.chatPins.first(where: { host.state(of: $0)?.isUpdated == true })
                ?? host.chatPins.first(where: { host.state(of: $0)?.allowsSourceReturn == true }) {
                conversation.inspector.jumpToSource(first, state: host.state(of: first))
                jumped = true
            }
        }
    }

    /// `-HERMES_SEND_FIRST <text>` sends that first, in the chat `-HERMES_SEND` then goes to, and
    /// waits for its reply to finish: the long turn's follow-up can then quote a finished reply
    /// (`-HERMES_FOLLOWUP_QUOTE`) with no tap, since Reply isn't offered while a turn runs. It
    /// gives up after 60 s and `-HERMES_SEND` goes anyway.
    private func sendDebugFirst(_ text: String?, in conversation: ConversationModel) async {
        guard let text else { return }
        // A Bot chat can already end in a finished reply; only a newer one is this message's.
        let before = conversation.rows.last { if case .assistant = $0 { true } else { false } }?.id
        conversation.draft = text
        conversation.send()
        for _ in 0..<240 {
            try? await Task.sleep(for: .milliseconds(250))
            guard !conversation.isWorking, !conversation.isFinishing,
                  case .assistant(let turn)? = conversation.rows.last(where: { if case .assistant = $0 { true } else { false } }),
                  turn.id != before, turn.state == .complete else { continue }
            return
        }
        Self.debugLogger.error("HERMES_SEND_FIRST: no finished reply after 60 s")
    }

    /// `-HERMES_HELPERS team|helper:<n>|steer:<n>|stop:<n>` opens the chat's latest team, its helper
    /// n, a steer to it, or stops it, `-HERMES_HELPERS_AFTER <seconds>` after launch (helper screenshots).
    /// `-HERMES_CHECKPOINTS review|undo|timeline|detail[:n]|off|restore-all[:n]` (screenshots).
    private func openDebugCheckpoints(in workspace: BotWorkspace) async {
        guard let action = LaunchFlags.take("HERMES_CHECKPOINTS") else { return }
        let conversation = workspace.currentConversation
        let checkpoints = conversation.checkpoints
        for _ in 0..<60 where checkpoints.list == nil {
            try? await Task.sleep(for: .milliseconds(250))
            if !conversation.items.isEmpty, checkpoints.list == nil { await checkpoints.refresh() }
        }
        let parts = action.split(separator: ":")
        let index = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
        let row = checkpoints.timeline.indices.contains(index - 1) ? checkpoints.timeline[index - 1] : nil
        try? await Task.sleep(for: .milliseconds(600))
        switch parts[0] {
        case "review":
            if let turnID = checkpoints.latestEditingTurnID { checkpoints.sheet = .review(turnID: turnID) }
        case "undo":
            if let turnID = checkpoints.latestEditingTurnID { checkpoints.undo(turnID: turnID) }
        case "timeline":
            checkpoints.showTimeline()
        case "detail":
            checkpoints.showTimeline(selecting: row)
        case "restore-all":
            if let row { checkpoints.sheet = .confirm(CheckpointsModel.Target(checkpoint: row)) }
        case "off":
            checkpoints.sheet = .off
        default:
            break
        }
    }

    /// `-HERMES_DEEP_RETURN changes|board|back|mismatch|restore`, with `-HERMES_OPEN chat:<session id>`:
    /// the latest changed turn's links, its Board card, Back to Turn N from it, the same with a
    /// Bot's chat shown in between, or the Restore Files sheet (`docs/checkpoints.md` §2.1).
    private func openDebugDeepReturn(in workspace: BotWorkspace) async {
        guard let state = LaunchFlags.take("HERMES_DEEP_RETURN") else { return }
        let conversation = workspace.currentConversation
        for _ in 0..<60 where conversation.latestChangesKey == nil || workspace.roster?.isConnected != true {
            try? await Task.sleep(for: .milliseconds(250))
        }
        guard let key = conversation.latestChangesKey else { return }
        let deepReturn = workspace.deepReturn
        await deepReturn.verify(key, in: conversation)
        try? await Task.sleep(for: .milliseconds(800))
        guard state != "changes" else { return conversation.inspector.showChanges(turn: key) }
        guard case .verified(let chain)? = deepReturn.outcome(for: key, in: conversation) else {
            Self.debugLogger.error("HERMES_DEEP_RETURN: the turn's links aren't verified")
            return
        }
        if state == "restore" {
            guard let checkpoint = chain.checkpoint else { return }
            conversation.checkpoints.confirmRestoreFiles(checkpoint, turnNumber: chain.link.turnNumber, turnFiles: chain.turn.changedFiles)
            return
        }
        deepReturn.openBoardCard(of: chain, from: conversation, focus: "deepReturn.board")
        for _ in 0..<40 where !deepReturn.canReturn { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(2))
        if state == "mismatch", let board = workspace.selection, let card = chain.link.boardCardID,
           let other = workspace.roster?.visibleBots.first(where: { $0.name != chain.link.profile }) {
            // A screen at a time, as a person gets there: an iPhone pushes each one. A screen
            // still sliding away takes the selection back with it, so each is chosen until it stays.
            workspace.shownBoard?.openCardID = nil
            try? await Task.sleep(for: .seconds(1))
            for next in [.bot(other.name), board] {
                for _ in 0..<5 where workspace.selection != next {
                    workspace.selection = next
                    try? await Task.sleep(for: .milliseconds(1500))
                }
            }
            workspace.shownBoard?.openCardID = card
            try? await Task.sleep(for: .seconds(1))
        }
        if state != "board" { deepReturn.returnToTurn(reduceMotion: false) }
    }

    private func openDebugHelpers(in workspace: BotWorkspace) async {
        guard let action = LaunchFlags.take("HERMES_HELPERS") else { return }
        let delay = UserDefaults.standard.string(forKey: "HERMES_HELPERS_AFTER").flatMap(Double.init) ?? 6
        try? await Task.sleep(for: .seconds(delay))
        let conversation = workspace.currentConversation
        let store = conversation.helpers
        guard let team = store.teams.last else { return }
        let parts = action.split(separator: ":")
        let index = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
        let helper = team.topLevel.first { $0.taskIndex == index - 1 }
        store.shownTeam = team.id
        guard parts[0] != "team", let helper else { return }
        try? await Task.sleep(for: .milliseconds(700))
        store.shownHelper = helper.id
        if parts[0] == "stop" {
            try? await Task.sleep(for: .milliseconds(700))
            store.stop(helper)
        }
        if parts[0] == "steer" {
            try? await Task.sleep(for: .milliseconds(700))
            conversation.helperSteerTarget = HelperSteerTarget(helperID: helper.id, number: team.number(of: helper))
            // `-HERMES_HELPERS_NOTE <text>` sends it.
            if let note = UserDefaults.standard.string(forKey: "HERMES_HELPERS_NOTE"), !note.isEmpty {
                try? await Task.sleep(for: .milliseconds(600))
                conversation.draft = note
                conversation.send()
            }
        }
    }

    private static let debugLogger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "debug")

    private func sendDebugFollowUp(in conversation: ConversationModel, workspace: BotWorkspace) async {
        guard let followUps = UserDefaults.standard.string(forKey: "HERMES_FOLLOWUP"), !followUps.isEmpty else { return }
        let delay = UserDefaults.standard.string(forKey: "HERMES_FOLLOWUP_AFTER").flatMap(Double.init) ?? 2
        try? await Task.sleep(for: .seconds(delay))
        let modes = (UserDefaults.standard.string(forKey: "HERMES_FOLLOWUP_MODE") ?? "").split(separator: "|").map(String.init)
        // `-HERMES_FOLLOWUP_SEND <seconds>` waits that long between typing and sending (time to see
        // the bar and the field); `YES` keeps 0.6 s. The number is read first because `bool` reads
        // any number but 0 as YES.
        let sendSeconds = UserDefaults.standard.double(forKey: "HERMES_FOLLOWUP_SEND")
        let sendPause: Double? = sendSeconds > 0 ? sendSeconds : UserDefaults.standard.bool(forKey: "HERMES_FOLLOWUP_SEND") ? 0.6 : nil
        for (index, followUp) in followUps.split(separator: "|").map(String.init).enumerated() {
            if index > 0 { try? await Task.sleep(for: .seconds(1.2)) }
            let mode = modes.indices.contains(index) ? FollowUpMode(rawValue: modes[index]) : modes.last.flatMap(FollowUpMode.init(rawValue:))
            conversation.followUpPick = mode
            // `-HERMES_FOLLOWUP_QUOTE <words>` quotes those words from the newest finished reply that
            // has them, through the same call Reply makes, so the follow-up carries them in every
            // mode (`docs/follow-ups.md` §1). On the Mac, Reply isn't offered while a turn runs.
            if index == 0, let words = UserDefaults.standard.string(forKey: "HERMES_FOLLOWUP_QUOTE"), !words.isEmpty {
                let source = conversation.rows.last { row in
                    guard case .assistant(let turn) = row else { return false }
                    return turn.state == .complete && turn.copyableText.contains(words)
                }
                if let source {
                    // The name the transcript passes Reply: `TranscriptView.botTitle`, else "Hermes".
                    let author = conversation.botName.flatMap { workspace.roster?.bot(named: $0)?.title } ?? "Hermes"
                    conversation.reply(to: source.id, author: author, passage: words)
                } else {
                    Self.debugLogger.error("HERMES_FOLLOWUP_QUOTE: no finished reply has those words")
                }
            }
            // `-HERMES_FOLLOWUP_IMAGE <path>` attaches that picture to the follow-up, as a paste does
            // (a photo sent while a turn runs, without the system's picker or the clipboard).
            if index == 0, let path = UserDefaults.standard.string(forKey: "HERMES_FOLLOWUP_IMAGE"),
               let data = FileManager.default.contents(atPath: path), let image = await ImageAttachment.make(from: data) {
                conversation.attachments.append(image)
            }
            conversation.draft = followUp
            if let sendPause {
                try? await Task.sleep(for: .seconds(sendPause))
                conversation.send()
            }
        }
    }

    /// `-HERMES_PROJECT_SHEET new|edit:<id>|move:<session id>|runin` opens a projects sheet once
    /// the projects have loaded (screenshots).
    private func openProjectSheet(in workspace: BotWorkspace) async {
        guard let sheet = UserDefaults.standard.string(forKey: "HERMES_PROJECT_SHEET") else { return }
        for _ in 0..<40 where !workspace.projects.isAvailable {
            try? await Task.sleep(for: .milliseconds(250))
        }
        try? await Task.sleep(for: .milliseconds(600))
        let projects = workspace.projects!
        switch sheet {
        case "new": projects.editing = .new(folder: nil)
        case let value where value.hasPrefix("edit:"): projects.editing = .edit(String(value.dropFirst(5)))
        case let value where value.hasPrefix("move:"):
            let id = String(value.dropFirst(5))
            projects.movingSession = workspace.session(forKey: id) ?? HermesSession(id: id)
        case "runin": projects.runInConversation = workspace.currentConversation
        default: break
        }
    }

    /// The board's debug flags (screenshots): a card open, a column, a sheet.
    private func openDebugBoard(_ board: BoardModel) async {
        let defaults = UserDefaults.standard
        for _ in 0..<60 where board.phase != .ready {
            try? await Task.sleep(for: .milliseconds(250))
        }
        if let column = defaults.string(forKey: "HERMES_BOARD_COLUMN") { board.visibleColumn = column }
        try? await Task.sleep(for: .milliseconds(500))
        if let card = defaults.string(forKey: "HERMES_BOARD_CARD") { board.openCardID = card }
        guard let sheet = defaults.string(forKey: "HERMES_BOARD_SHEET") else { return }
        try? await Task.sleep(for: .milliseconds(800))
        let card = board.openCardID.flatMap(board.card)
        switch sheet {
        case "new": board.newCard = BoardModel.NewCardTarget()
        case "assign": board.assigning = card
        case "reopen": board.reopening = card
        case "watch": board.watching = card
        case "edit": board.editing = card
        default: break
        }
    }

    /// `-HERMES_OPEN_PAIRING YES|reveal` opens the current gateway's pairing code;
    /// `-HERMES_OPEN_LINK <url>` opens a pairing link; `-HERMES_OPEN_QUICK <query>` opens
    /// Quick Open (screenshot and flow tests).
    private func openDebugSheet() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: "HERMES_OPEN_PAIRING") != nil, let botID = gatewayID {
            router.sheet = .pairing(botID)
        } else if let link = defaults.string(forKey: "HERMES_OPEN_LINK").flatMap(URL.init(string:)) {
            router.open(link)
        } else if defaults.string(forKey: "HERMES_OPEN_QUICK") != nil, windowWorkspace != nil {
            router.sheet = .quickOpen
        } else if defaults.string(forKey: "HERMES_OPEN") == "settings" {
            router.sheet = .settings
        } else if defaults.string(forKey: "HERMES_OPEN") == "add-gateway" {
            router.sheet = .addGateway
        }
    }
    #endif
}

#if os(macOS)
/// Tells the result routing which window this is, with the scene's `openWindow`. It reads that
/// action here, not in `RootView`: the scene hands out a new one several times at launch, and in
/// `RootView` each was a pass of the whole window (`docs/chat.md` §3c).
private struct WindowReporting: View {
    let router: WindowRouter
    let app: AppModel
    @Environment(\.openWindow) private var openWindow
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        ResultWindowReporter { [router, app, openWindow] window in
            MacResultWindows.shared.chatWindowAppeared(window, router: router, app: app, openWindow: openWindow)
        }
        #if DEBUG
        // `-HERMES_CHANGELOG YES|private|settings`: the Version History window, on this build or
        // the private beta, or Settings → General with its Version History row (screenshots).
        .task {
            guard let page = DebugFlags.versionHistory else { return }
            try? await Task.sleep(for: .seconds(2))
            if page == "settings" {
                openSettings()
            } else {
                openWindow(id: VersionHistoryWindow.id)
            }
        }
        #endif
    }
}
#endif

/// One split view everywhere (`docs/design-to-swiftui.md` §6): the system sidebar beside the
/// detail on iPad and Mac; on iPhone it collapses to the chat list, and what is picked pushes
/// over it with the system back button and swipe.
struct MainView: View, Equatable {
    @Bindable var workspace: BotWorkspace

    /// The window compares by its gateway (`.equatable()` in `RootView`): SwiftUI's own comparison
    /// never held, so each pass of the root (the scene's phase, the app's gateways) redrew the
    /// whole split view, and the chat screen under it, at launch (`docs/chat.md` §3c).
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.workspace === rhs.workspace
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    /// iPad: the Inspector hid the sidebar.
    @State private var teamHidesSidebar = false
    #if os(iOS)
    /// The window's width: the Inspector's widest panel.
    @State private var windowWidth: CGFloat = 0
    /// The window's size as last shown, which `windowWidth` follows (`LayoutBucket.moves`).
    @State private var windowSize = CGSize.zero
    /// The whole window's height, the keyboard's share included, in 16 pt steps: whether the
    /// window is wider than tall (`docs/inspector.md` §1a).
    @State private var windowHeight: CGFloat = 0
    #endif
    @State private var boardHidesSidebar = false
    /// A window taller than wide or under 700 pt (an iPad, or the iPhone Duo's inner display, in
    /// portrait): the sidebar rests hidden so the detail runs full width; the system's sidebar
    /// button brings it back beside the detail (`WindowLayout.restsSidebarHidden`,
    /// `docs/design-to-swiftui.md` §6).
    @State private var isPortraitLike = false
    /// iPhone (and an iPad window narrow enough to collapse): the list or what was picked. Kept
    /// through rotation, so turning the device keeps the open chat.
    @State private var compactColumn = NavigationSplitViewColumn.sidebar
    #if os(iOS)
    /// iPhone: the window was back on the list, so it opens there again with the chat unpushed
    /// (`WindowPlace` reads it).
    @SceneStorage("window.onList") private var storedOnList = false
    #endif

    #if os(macOS)
    /// The window's width: the Inspector's widest panel. Read from the window, which keeps it
    /// across gateways: kept here, each gateway's split view started at 0 and redrew itself and
    /// its chat once it measured. It moves in 32 pt steps, since the Mac reads it only for the
    /// Inspector's 60% limit and every point of a live resize redrew the chat (`docs/chat.md` §3c).
    private var windowWidth: CGFloat {
        LayoutBucket.rounded(CGFloat(router?.layout.width ?? 0), step: 32)
    }
    #endif

    var body: some View {
        #if DEBUG
        let _ = LaunchTrace.body("MainView") { Self._printChanges() }
        #endif
        splitView
            // Its own view, new for each gateway: its handlers never redraw the split view.
            .background { WindowPlace(workspace: workspace).id(workspace.id) }
            #if os(macOS)
            // Behind the split view rather than around it: a gateway whose Bots come or go, or
            // the next gateway, swaps these and leaves the split view as it is.
            .background {
                Color.clear
                    .frame(width: 0, height: 0)
                    .modifier(BotSheets(workspace: workspace))
                    .modifier(ProjectSheets(workspace: workspace))
                    .id(workspace.id)
            }
            #endif
            // Replies' pictures from the gateway itself show by themselves (`WebLink.isOnGateway`).
            .environment(\.gatewayHosts, workspace.bot.hosts)
            #if os(iOS)
            .modifier(BotSheets(workspace: workspace))
            .modifier(ProjectSheets(workspace: workspace))
            #endif
            // A media card's pictures and videos open full screen over the whole window.
            .mediaViewerHost(for: workspace.id)
            #if os(macOS)
            // ⌘K: the search palette over the window; a click outside closes it.
            // Its animation stays inside the overlay: on the window, opening ⌘K animated every
            // other change in the window that happened with it.
            .overlay(alignment: .top) {
                ZStack(alignment: .top) {
                    if let router, router.showsSearchPalette {
                        Color.black.opacity(0.001)
                            .onTapGesture { router.showsSearchPalette = false }
                        SearchPalette(workspace: workspace, router: router)
                            .id(workspace.id)
                            .padding(.top, 72)
                            .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                    }
                }
                .animation(.snappy(duration: 0.18), value: router?.showsSearchPalette)
            }
            #if DEBUG
            // `-HERMES_PALETTE <text>` opens ⌘K with it typed (screenshots).
            .task {
                guard UserDefaults.standard.string(forKey: "HERMES_PALETTE") != nil else { return }
                for _ in 0..<40 where workspace.roster?.isConnected != true {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                try? await Task.sleep(for: .seconds(1))
                router?.showsSearchPalette = true
            }
            #endif
            #endif
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            SidebarView(workspace: workspace)
                .id(workspace.id)
                .environment(\.sidebarIsCompact, horizontalSizeClass == .compact)
                #if os(macOS)
                // Its height never comes from what it shows either: the footer's priority notice
                // counts its wrapping text at its narrowest, taller than the window, and the whole
                // window was laid out that tall, its top under the title bar and its bottom cut off.
                .frame(minHeight: 0, maxHeight: .infinity)
                #endif
                .navigationSplitViewColumnWidth(min: 240, ideal: 290, max: 380)
                #if os(macOS)
                // Below the cutoff the window's own sidebar button would dock the sidebar and
                // squeeze the chat; `NarrowWindow`'s button brings it over the chat instead. The
                // system button is removed from the sidebar column: from around it, it stays. Only
                // while narrow, and from a view behind the list: on the column itself, even
                // removing nothing, it sent the sidebar's Filter into the toolbar's » overflow.
                .background {
                    if router?.layout.isNarrow == true {
                        Color.clear.toolbar(removing: .sidebarToggle)
                    }
                }
                #endif
        } detail: {
            DetailStack(workspace: workspace)
            #if os(macOS)
            // The minimised call's pill on every page, and what keeps the call on screen
            // (`docs/voice.md` §4.5).
            .modifier(CallPillHost())
            #endif
        }
        .navigationSplitViewStyle(.balanced)
        // Measured around the columns, not inside one: a column's limits taken from its own width
        // kept the Mac's split view resizing it in a loop until AppKit gave up and crashed.
        .environment(\.windowWidth, windowWidth)
        #if os(macOS)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            router?.updateLayout { $0.resize(to: Double(width)) }
        }
        #else
        // iPad compares the width with the sidebar's cutoff and the window's height, so it moves
        // in 16 pt steps but at once across the cutoff or when the window turns: every point of a
        // Stage Manager resize or a keyboard's slide redrew the whole split view.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            guard LayoutBucket.moves(windowSize, to: size, step: 16, widthMarks: [WindowLayout.sidebarCutoff])
            else { return }
            windowSize = size
            windowWidth = size.width
        }
        .environment(\.windowHeight, windowHeight)
        .background {
            // Measured past every safe area: the keyboard's slide shortens the chat, and a
            // portrait window then read as landscape and docked the Inspector beside the chat.
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { LayoutBucket.rounded($0.size.height, step: 16) } action: { height in
                    if height != windowHeight { windowHeight = height }
                }
        }
        #endif
        #if os(macOS)
        .modifier(NarrowWindow(workspace: workspace, columnVisibility: $columnVisibility))
        #endif
        #if os(iOS)
        // Something was picked (a row, a link, a notification, New Chat): a collapsed window
        // pushes it; in portrait the sidebar the system button brought back steps aside.
        .onChange(of: workspace.navigation.pushes) {
            // Over a project's home the split view's column is left alone (`homeUnderList`).
            if workspace.navigation.homeUnderList == nil { compactColumn = .detail }
            if horizontalSizeClass != .compact, isPortraitLike, !boardHidesSidebar, columnVisibility != .detailOnly {
                withAnimation(Theme.snappy) { columnVisibility = .detailOnly }
            }
        }
        // What was on show went away (its chat deleted or archived): a collapsed window goes back
        // to the list.
        .onChange(of: workspace.navigation.pops) {
            compactColumn = .sidebar
        }
        // A link asked for the chat list (`docs/notifications.md` §4): a sidebar put away comes
        // out, as its button would bring it, and what was open stays beside it.
        .onChange(of: workspace.chatListRequests) {
            if horizontalSizeClass != .compact, columnVisibility == .detailOnly {
                withAnimation(Theme.snappy) { columnVisibility = .all }
            }
        }
        // Back on the list (iPhone), the chat under it isn't open: its replies count as unread.
        // A project's home under a split view that says the list is shows the project
        // (`CompactNavigation.homeUnderList`).
        .onChange(of: horizontalSizeClass == .compact && compactColumn != .detail && workspace.navigation.homeUnderList == nil,
                  initial: true) { _, showsList in
            workspace.setShowsDetail(!showsList)
        }
        // Only a change the person made is kept: the list the window first draws isn't one, and
        // neither is the list a split view reports over a project's home.
        .onChange(of: compactColumn) { _, column in
            guard horizontalSizeClass == .compact, workspace.navigation.homeUnderList == nil else { return }
            storedOnList = column != .detail
        }
        .onGeometryChange(for: Bool.self) { proxy in
            WindowLayout.restsSidebarHidden(width: proxy.size.width, height: proxy.size.height)
        } action: { portraitLike in
            isPortraitLike = portraitLike
            // Turning the iPad puts the sidebar where that orientation keeps it, unless the
            // Inspector or the Board has it hidden. It waits a turn: set during the split view's
            // first layout, the change was overwritten and portrait kept the sidebar docked.
            Task {
                guard horizontalSizeClass != .compact, !teamHidesSidebar, !boardHidesSidebar else { return }
                columnVisibility = restingVisibility
            }
        }
        // iPad: the Inspector hides the sidebar while it's open beside the chat; the system's
        // sidebar button brings it back. At once under Reduce Motion or Low Power Mode, as the
        // Review Desk does (`docs/inspector.md` §1a).
        .onChange(of: router?.inspectorIsOpen ?? false) { _, isOpen in
            guard horizontalSizeClass != .compact else { return }
            teamHidesSidebar = isOpen
            let animation = reduceMotion || PowerState.shared.isLowPower ? nil : Theme.snappy
            withAnimation(animation) { columnVisibility = isOpen ? .detailOnly : restingVisibility }
        }
        // iPad: the Board takes the sidebar's room (`ipadBoard`); its back button returns to the
        // project.
        .onChange(of: workspace.selection, initial: true) { _, selection in
            let isBoard = if case .board = selection { true } else { false }
            guard isBoard != boardHidesSidebar else { return }
            boardHidesSidebar = isBoard
            guard horizontalSizeClass != .compact else { return }
            withAnimation(Theme.snappy) { columnVisibility = isBoard ? .detailOnly : restingVisibility }
        }
        #endif
    }

    /// Where the sidebar sits when nothing hides it: beside the detail, or in portrait put away
    /// until the system's sidebar button brings it back.
    private var restingVisibility: NavigationSplitViewVisibility {
        isPortraitLike ? .detailOnly : .all
    }
}

/// Where a window is on its gateway: brought back as the window opens, and kept as it moves. It
/// draws nothing. The window holds one for each gateway it shows, so nothing of the last
/// gateway's place carries over to the next.
private struct WindowPlace: View {
    let workspace: BotWorkspace

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(WindowRouter.self) private var router: WindowRouter?
    /// What this window showed (a task list, Skills, a project, a chat), restored with the window.
    @SceneStorage("window.selection") private var storedSelection: String?
    /// The gateway that selection is on: a Mac window waiting for its own gateway mustn't take
    /// another gateway's chat, and its restored chat must not open on another gateway.
    @SceneStorage("window.selectionGateway") private var storedSelectionGateway: String?
    /// iPhone: the window was back on the list, so it opens there again with the chat unpushed.
    @SceneStorage("window.onList") private var storedOnList = false
    /// Where the window was, held back while a notice or link decided what to show: it comes back
    /// if that opened nothing (`docs/notifications.md` §3).
    @State private var heldRestore: String?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .task {
                // The window comes back where it was (Tasks keeps its task; see TasksSplitView).
                // One saved before selections named their gateway counts as this one's.
                let onThisGateway = storedSelectionGateway.map { $0 == workspace.id.uuidString } ?? true
                var restored = onThisGateway ? storedSelection : nil
                #if DEBUG
                // `-HERMES_RESTORE bot:ops` (or `session:<key>`): as if the window had been showing it.
                restored = UserDefaults.standard.string(forKey: "HERMES_RESTORE") ?? restored
                #endif
                if workspace.selection == nil, let restored {
                    reopen(restored)
                }
            }
            // The Mac restores a window's saved state after it appears (`docs/connecting-and-voice.md`
            // §8): a stored selection this window didn't write is where it was, if it's on this gateway.
            .onChange(of: storedSelection) { _, stored in
                guard let stored, stored != workspace.selection?.storedValue,
                      storedSelectionGateway == workspace.id.uuidString else { return }
                reopen(stored)
            }
            // The notice or link a restore waited for decided: if it opened nothing, the window
            // comes back where it was, unless the person picked something meanwhile.
            .onChange(of: workspace.outsideRouteSettles) {
                guard let held = heldRestore else { return }
                heldRestore = nil
                if workspace.outsideRouteReleased, workspace.selection == nil { reopen(held) }
            }
            // The gateway listed its Bots: a restored chat with a Bot that's gone falls back to
            // the list (`docs/connecting-and-voice.md` §8).
            .onChange(of: workspace.roster?.hasLiveList == true) { _, live in
                if live { workspace.checkRestoredBot() }
            }
            // Another chat, Bot or page: the composer it typed into is gone.
            .onChange(of: workspace.selection) {
                // Something is on screen now: a restore held back for a notice or link is dropped.
                heldRestore = nil
                #if os(macOS)
                router?.updateLayout { $0.closeSidebarOver() }
                #endif
                storedSelectionGateway = workspace.id.uuidString
                storedSelection = workspace.selection?.storedValue
                Keyboard.dismiss()
                #if DEBUG && os(iOS)
                FrameMonitor.shared.mark("selection changed")
                #endif
            }
            #if os(macOS)
            // Something was picked (a row, a link, a notification, New Chat): the sidebar brought
            // over the chat in a narrow window steps aside.
            .onChange(of: workspace.navigation.pushes) {
                router?.updateLayout { $0.closeSidebarOver() }
            }
            // A link asked for the chat list (`docs/notifications.md` §4): a sidebar put away comes
            // out, as its button would bring it, and what was open stays beside it.
            .onChange(of: workspace.chatListRequests) {
                if router?.layout.showsSidebar == false { router?.toggleSidebar() }
            }
            #endif
    }

    private func reopen(_ stored: String) {
        // A notice or link tapped while the app started wins over where the window was. One still
        // deciding keeps the restore for when it opens nothing.
        heldRestore = nil
        switch workspace.outsideHold {
        case .deciding:
            heldRestore = stored
            return
        case .chosen:
            return
        case .free:
            break
        }
        guard let item = SidebarItem(storedValue: stored) else { return }
        // The list the item lives in, since the window may have been on the other one.
        switch item {
        case .project: workspace.sidebarMode = .chats
        case .bot, .botChat, .group: if workspace.roster != nil { workspace.sidebarMode = .bots }
        default: break
        }
        if !workspace.openAtLaunch(item, pushed: !(horizontalSizeClass == .compact && storedOnList)) {
            // Its Bot is gone: the window stays where it is, and doesn't come back to that chat.
            storedSelection = workspace.selection?.storedValue
        }
    }
}

#if os(macOS)
/// A Mac window's width decides where the sidebar sits (`docs/chat.md` §4, `WindowLayout`): beside
/// the chat from 700 pt, put away below it, and brought back over the chat by its button, ⌃⌘S or
/// View > Show Sidebar. Opening the Inspector beside the chat under 1,400 pt collapses the sidebar
/// (`docs/inspector.md` §1); closing it brings the sidebar back.
private struct NarrowWindow: ViewModifier {
    let workspace: BotWorkspace
    @Binding var columnVisibility: NavigationSplitViewVisibility

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var voiceOverOnButton: Bool

    private var layout: WindowLayout { router?.layout ?? WindowLayout() }

    func body(content: Content) -> some View {
        let layout = layout
        let over = layout.isNarrow && layout.showsSidebarOver
        content
            .environment(\.windowIsNarrow, layout.isNarrow)
            .environment(\.sidebarShowsOverChat, over)
            .environment(\.panelOverChat, over)
            .toolbar(removing: over ? .title : nil)
            .toolbar {
                if layout.isNarrow {
                    ToolbarItem(placement: .navigation) {
                        Button {
                            router?.toggleSidebar()
                        } label: {
                            Image(systemName: "sidebar.left")
                        }
                        .accessibilityLabel("Show Sidebar")
                        .help("Show Sidebar (⌃⌘S)")
                        .accessibilityFocused($voiceOverOnButton)
                    }
                    .hidden(over)
                }
            }
            .overlay {
                if over, let router {
                    SidebarOverChat(workspace: workspace, router: router)
                        .id(workspace.id)
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : Theme.snappy, value: over)
            .onChange(of: over) { _, shows in
                // VoiceOver goes back to the button that brought the sidebar.
                if !shows { voiceOverOnButton = true }
            }
            .onChange(of: layout.docksSidebar, initial: true) { _, docks in
                let visibility: NavigationSplitViewVisibility = docks ? .all : .detailOnly
                guard columnVisibility != visibility else { return }
                withAnimation(reduceMotion ? nil : Theme.snappy) { columnVisibility = visibility }
            }
            .onChange(of: columnVisibility) { _, visibility in
                let shown = visibility != .detailOnly
                if router?.layout.isNarrow == true {
                    // Nothing docks the sidebar in a narrow window; its button brings it over.
                    if shown { columnVisibility = .detailOnly }
                } else {
                    router?.updateLayout { $0.sidebarChanged(shown: shown) }
                }
            }
            .onChange(of: router?.inspectorIsOpen ?? false) { _, isOpen in
                router?.updateLayout { $0.inspectorChanged(open: isOpen) }
            }
    }
}
#endif

/// New Bot, Edit Bot and Routines, presented for the whole window.
private struct BotSheets: ViewModifier {
    let workspace: BotWorkspace

    func body(content: Content) -> some View {
        if let roster = workspace.roster {
            content
                .onChange(of: roster.isCreatingBot || roster.isCreatingGroup || roster.editingBot != nil || roster.routinesBot != nil) { _, presenting in
                    if presenting { Keyboard.dismiss() }
                }
                .sheet(isPresented: Binding(get: { roster.isCreatingBot }, set: { roster.isCreatingBot = $0 })) {
                    BotSheet(roster: roster, mode: .create) { name in
                        roster.isCreatingBot = false
                        if let name {
                            workspace.sidebarMode = .bots
                            workspace.selection = .bot(name)
                        }
                    }
                    #if os(macOS)
                    .frame(width: 480).frame(minHeight: 420, idealHeight: 640)
                    #endif
                }
                .sheet(isPresented: Binding(get: { roster.isCreatingGroup }, set: { roster.isCreatingGroup = $0 })) {
                    NewGroupSheet(roster: roster) { room in
                        roster.isCreatingGroup = false
                        if let room {
                            workspace.sidebarMode = .bots
                            workspace.selection = .group(room.id)
                        }
                    }
                }
                .sheet(item: Binding(get: { roster.editingBot.map(BotSheetTarget.init) }, set: { roster.editingBot = $0?.name })) { target in
                    BotSheet(roster: roster, mode: .edit(target.name), workspace: workspace) { _ in
                        roster.editingBot = nil
                    }
                    #if os(macOS)
                    .frame(width: 480).frame(minHeight: 420, idealHeight: 600)
                    #endif
                }
                .modifier(BotChatPrompts(roster: roster))
                .sheet(item: Binding(get: { roster.routinesBot.map(BotSheetTarget.init) }, set: { roster.routinesBot = $0?.name })) { target in
                    RoutinesView(roster: roster, botName: target.name, focus: roster.routinesFocus,
                                 gatewayProfile: workspace.bot.profileName, openRun: { run, routine in
                        // A run the gateway's profile keeps opens in Chats, like a task's run.
                        roster.routinesBot = nil
                        roster.routinesFocus = nil
                        TaskRuns.open(run, titled: routine, in: workspace)
                    }) {
                        roster.routinesBot = nil
                        roster.routinesFocus = nil
                    }
                    #if os(macOS)
                    .frame(width: 520).frame(minHeight: 420, idealHeight: 620)
                    #endif
                }
        } else {
            content
        }
    }
}

private struct BotSheetTarget: Identifiable {
    let name: String
    var id: String { name }
}

/// The main area and what's pushed over it: a project's Board, the card an iPhone opens there, and
/// on compact widths a chat opened from the project's home. The back button and swipe are the
/// system's and lead to the project (`docs/projects.md` §2).
///
/// One path, worked out from what's selected, holds them all. When the project pushed its Board and
/// the Board pushed its card, each with a destination of its own, an iPhone could go on updating
/// one because of the other without end, and froze as the card opened.
private struct DetailStack: View {
    let workspace: BotWorkspace

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private enum ProjectScreen: Hashable {
        case board(String)
        case card(String, project: String)
        case chat(UUID)
    }

    private var isCompact: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    var body: some View {
        NavigationStack(path: Binding { path } set: { goBack(to: $0) }) {
            DetailView(workspace: workspace)
                #if os(macOS)
                // The column fills its room, and its minimum never comes from what it shows. A
                // chat's minimum counted its question card at its narrowest, picks as tall as
                // their text, far taller than the window; while the window wasn't on screen
                // (locked, another Space, behind other windows) AppKit re-solved the column's
                // constraints until it gave up and threw (`docs/development.md`).
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                #endif
                .navigationDestination(for: ProjectScreen.self) { pushed($0) }
        }
    }

    private var path: [ProjectScreen] {
        switch workspace.detailRoute(compact: isCompact) {
        case .board(let id):
            // Wider windows show the card beside the Board or in a sheet (`BoardCardPresentation`).
            guard isCompact, let card = workspace.board(for: id).openCardID else { return [.board(id)] }
            return [.board(id), .card(card, project: id)]
        case .projectChat:
            return [.chat(workspace.currentConversation.id)]
        default:
            return []
        }
    }

    @ViewBuilder
    private func pushed(_ screen: ProjectScreen) -> some View {
        switch screen {
        case .board(let id):
            BoardScreen(workspace: workspace, projectID: id)
        case .card(let card, let id):
            BoardCardDetailView(model: workspace.board(for: id), cardID: card)
        case .chat(let conversationID):
            // By the conversation it pushed with: going back selects the project before the chat
            // has slid away, and it keeps its transcript meanwhile.
            ChatScreen(conversation: workspace.loadedConversation(id: conversationID) ?? workspace.currentConversation,
                       workspace: workspace)
                .equatable()
        }
    }

    /// The person went back. From a card that's its Board; from the Board or a chat, the project.
    /// The chat stays as read as it was: the project is selected, so its replies count as unread
    /// again (`docs/inbox.md` §4).
    private func goBack(to shorter: [ProjectScreen]) {
        guard shorter.count < path.count else { return }
        let route = workspace.detailRoute(compact: isCompact)
        if isCompact, case .board(let id) = route { workspace.board(for: id).openCardID = nil }
        guard shorter.isEmpty, case .project(let id) = route.backSelection else { return }
        // A compact window is already on the project's home.
        if isCompact { workspace.returnToProject(id) } else { workspace.selection = .project(id) }
    }
}

/// The main area for the current sidebar selection.
struct DetailView: View {
    @Bindable var workspace: BotWorkspace

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// iPhone, and an iPad window too narrow for the sidebar: a chat opened from a project's home
    /// pushes over it.
    private var route: DetailRoute {
        #if os(iOS)
        workspace.detailRoute(compact: horizontalSizeClass == .compact)
        #else
        workspace.detailRoute(compact: false)
        #endif
    }

    #if os(macOS)
    /// The chat the screen keeps behind Bots, Tasks, Skills and projects: the last one shown.
    @State private var warmChat: ConversationModel?
    #endif

    var body: some View {
        #if DEBUG
        let _ = LaunchTrace.body("DetailView") { Self._printChanges() }
        #endif
        // Read so the screen is resolved again when the selection stays the same: the selected
        // row picked again, or what the window opened on once the gateway answers (`DetailPass`).
        let _ = workspace.detailPass
        #if os(macOS)
        // The chat screen stays under the other routes, still showing its last chat: going back
        // to it was a rebuild of its transcript, composer and toolbar, much of a switch's long
        // frame. Behind them it takes no clicks, keys or focus and counts as off screen
        // (`docs/chat.md` §3c). Behind a route it sets no window title, so the route's shows.
        let isChat = route == .chat
        ZStack {
            if !isChat {
                routeScreen
                    .id(workspace.id)
                    .zIndex(1)
            }
            ChatScreen(conversation: isChat ? workspace.currentConversation : shownWarmChat,
                       workspace: workspace, isActive: isChat)
                .equatable()
                .opacity(isChat ? 1 : 0)
                .allowsHitTesting(isChat)
                .disabled(!isChat)
                .accessibilityHidden(!isChat)
        }
        .onChange(of: isChat ? ObjectIdentifier(workspace.currentConversation) : nil, initial: true) {
            if route == .chat { warmChat = workspace.currentConversation }
        }
        .sheet(item: $workspace.openedFile) { file in
            GatewayFileSheet(file: file)
                .environment(\.references, ReferenceContext(workspace: workspace))
        }
        #else
        routeScreen
            .sheet(item: $workspace.openedFile) { file in
                GatewayFileSheet(file: file)
                    .environment(\.references, ReferenceContext(workspace: workspace))
            }
        #endif
    }

    #if os(macOS)
    /// The last chat shown, while this window still has it (a gateway reset forgets it).
    private var shownWarmChat: ConversationModel {
        if let warmChat, workspace.loadedConversation(id: warmChat.id) === warmChat { return warmChat }
        return workspace.currentConversation
    }
    #endif

    /// The screen for the route. The Mac shows its chat screen apart, kept warm under the others.
    @ViewBuilder
    private var routeScreen: some View {
        switch route {
        case .botsHome:
            if let roster = workspace.roster {
                BotsHomeView(roster: roster, workspace: workspace)
            }
        case .tasks:
            TasksView(workspace: workspace)
        case .skills:
            SkillsView(workspace: workspace)
        case .group(let id):
            if let rooms = workspace.roster?.groupRooms, let chat = rooms.chat(for: id) {
                GroupChatScreen(chat: chat, rooms: rooms, workspace: workspace)
                    .id(id)
            } else {
                StateMessage(symbol: "person.3", title: String(localized: "Group chat not found"), message: String(localized: "It may have been deleted on the gateway."))
            }
        case .project(let id), .board(let id), .projectChat(let id):
            // Its Board, and on iPhone a chat opened here, are pushed over it by `DetailStack`.
            ProjectHomeView(workspace: workspace, projectID: id)
                .id(id)
        case .allProjects:
            AllProjectsView(workspace: workspace)
        case .chat:
            // One screen for every chat: opening another one swaps its data and its transcript,
            // not the toolbar, the composer and its text view (that cost a long frame per switch).
            // The Mac's is the warm one in `body`.
            #if os(macOS)
            EmptyView()
            #else
            ChatScreen(conversation: workspace.currentConversation, workspace: workspace)
                .equatable()
            #endif
        }
    }
}

/// Runs something once the frame being prepared now is on screen: after the work a change
/// causes, not in the middle of it.
@MainActor
enum NextFrame {
    static func run(_ action: @escaping @MainActor () -> Void) {
        #if os(iOS)
        let ticker = Ticker(action: action)
        let link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        link.add(to: .main, forMode: .common)
        #else
        DispatchQueue.main.async { action() }
        #endif
    }

    #if os(iOS)
    private final class Ticker: NSObject {
        let action: @MainActor () -> Void
        private var ticks = 0
        init(action: @escaping @MainActor () -> Void) { self.action = action }

        /// The first tick can come before this frame's commit; the second is the next frame.
        @objc func tick(_ link: CADisplayLink) {
            ticks += 1
            guard ticks >= 2 else { return }
            link.invalidate()
            MainActor.assumeIsolated { action() }
        }
    }
    #endif
}

/// The software keyboard, put away when what it was typing into leaves the screen (another chat,
/// the list, a sheet). macOS has none to put away.
enum Keyboard {
    @MainActor static func dismiss() {
        #if os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}

/// What makes Hey Hermes look again: another gateway, or its Bot Mode connecting or dropping.
private struct HeyHermesTrigger: Equatable {
    var workspace: UUID?
    var connected: Bool
}

#if os(iOS)
/// Reads where this window's sheets open from the iPhone Duo's fold (`FoldLayout.sheetPlacement`,
/// `docs/iphone-duo-design.md` §1), measured over the whole window. The fold's region is there
/// from iOS 27.1; before it, sheets stay where the system puts them.
private struct FoldSheetReading: ViewModifier {
    @Binding var placement: FoldLayout.SheetPlacement

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.onGeometryChange(for: FoldLayout.SheetPlacement.self) { proxy in
                FoldLayout(size: proxy.size, divisions: proxy.reservedRegions(kind: .division).map(\.frame))
                    .sheetPlacement
            } action: { placement = $0 }
        } else {
            content
        }
    }
}

/// Puts a window's sheet where the fold asks: centered in the trailing half in book
/// (`duoBookSheet`). Always applied, so folding with a sheet open moves it rather than rebuilding it.
private struct FoldSheetPlacement: ViewModifier {
    let placement: FoldLayout.SheetPlacement

    func body(content: Content) -> some View {
        if #available(iOS 27, *) {
            content.presentationPlacement(placement == .trailing ? .trailing : .automatic)
        } else {
            content
        }
    }
}

/// The notice a window request that fell back to this window shows (`memoryNotice`, the design's
/// `duoOuterNewWindow`): one layer of Liquid Glass 12 pt above the
/// composer for 4 s, read out by VoiceOver, dismissed by a tap. It wraps upward at large text
/// sizes and fades in place under Reduce Motion, as Memory's notices do.
private struct WindowNoticeOverlay: ViewModifier {
    @Binding var notice: WindowNotice?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// The composer's height at this text size: the chat measures its own, so this follows it in
    /// step with Dynamic Type.
    @ScaledMetric(relativeTo: .body) private var composerHeight: CGFloat = 52

    /// The composer's gap to the bottom (`ChatScreen`: 14 pt in a wide window, 6 in a narrow
    /// one), the composer, and the design's 12 pt above it.
    private var bottomPadding: CGFloat {
        (horizontalSizeClass == .regular ? 14 : 6) + composerHeight + 12
    }

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let notice {
                Label {
                    Text(notice.notice.text)
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } icon: {
                    Image(systemName: notice.notice.symbol)
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: 420)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.horizontal, 20)
                .padding(.bottom, bottomPadding)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                .task(id: notice.id) {
                    AccessibilityNotification.Announcement(notice.notice.text).post()
                    guard (try? await Task.sleep(for: SceneActivation.Notice.duration)) != nil else { return }
                    withAnimation(Theme.snappy) { self.notice = nil }
                }
                .onTapGesture { withAnimation(Theme.snappy) { self.notice = nil } }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Dismisses the notice"))
            }
        }
        .animation(Theme.snappy, value: notice)
    }
}
#endif
