#if DEBUG && os(macOS)
import AppKit
import QuartzCore
import HermesKit
import HermesPush
import OSLog

/// Drives the Mac app from inside for checks, without touching the person's screen: a window on
/// another Space can't take input from outside (cua-driver refuses it), but the app can press its
/// own controls through its accessibility tree, as VoiceOver does, and hand a window a key
/// equivalent.
///
/// `-HERMES_MAC_DRIVE "wait 9; press Developer; wait 3; tap 150 190; wait 3; click top-button"`.
/// Steps: `wait <seconds>`; `press <label>` (a toolbar item); `tap <x> <y>` (points from the
/// Settings window's top left: a screenshot's pixels halved; `maintap <x> <y>` the same in the
/// main window, `sheettap <x> <y>` in a sheet over it); `click top-button` (the topmost AppKit button, which on a pushed page is its
/// back button); `key cmd+[`, `key return` (a sheet's default button); `tabs` (Settings tabs
/// shown and clipped; `maintabs` the chats window's toolbar items); `frame <width> <height>`
/// (resizes the chats window, top left kept, which a locked screen refuses from outside);
/// `menu <title>` (a menu bar menu's items and shortcuts, which a locked or off-Space screen
/// can't capture); `item <menu> > <item>` (chooses a menu bar item, as a click on it would);
/// `mainkey esc` (Esc in the chats window; `mainkey cmd+r` ⌘R there, then the menus; `mainkey
/// tab|up|down|left|right|return` typed there; `key cmd+r` ⌘R in Settings, then the menus); `sidebar`
/// (the sidebar button's action); `select group:<id>|bot:<name>` (a sidebar row, as a click on it
/// would; `select bots` the Bots home); `dump`, `views` and `toolbar` (the accessibility, content
/// and toolbar view trees, with frames; `maindump` the chats window's accessibility tree). The ⌘K
/// palette: `paletteopen`, `palettekey up|down|return|esc|space|cmd+return|cmd+<digit>`,
/// `palettetype <text>` (typed into its field as keys, one per character), `paletteblur` (takes
/// the field out of editing) and `palette` (the field's text, the field editor's corrections and
/// the chats windows' titles). `badge needsYou|unreadChats` sets what the Dock badge counts, as
/// Settings → Notifications → Dock Badge does, whose pop-up menu a drive can't use. `talk
/// close|miniaturize|minimise|show|end|hide|audio` closes, minimizes or collapses the call's window, or
/// does what the pill or Show Call, End Call, ⌘H and Audio & Voice… do; `talk` logs where the call shows. `mute
/// chat:<id>|bot:<name>|group:<id>` mutes that row until it's turned back on, as its context menu's
/// Mute does, whose submenu a drive can't use; `unread` and `read` with the same targets do what
/// its Mark as Unread and Mark as Read do (a group chat has only Mark as Read). `remove gateway
/// <name>` removes a gateway as Remove in Settings → Gateways does once confirmed, without the
/// alert; only a gateway on this Mac (127.0.0.1, localhost or ::1), so a run can't remove a real
/// one. `stopnotifications gateway <name>` does what Stop Notifications on that gateway's
/// notification page does once confirmed, `setup gateway <name>` what Set Up… on its row does, and
/// `checkagain gateway <name>` what Check Again on its row does, for a gateway on this Mac only;
/// `push` logs each gateway's notification state, the badge's count and the Dock's label;
/// `send <text>` sends that text in the open chat, and `runtime` logs its session on the backend
/// socket. The File tab's editor: `edittype <text>` types at its caret and `editcaret <offset>`
/// moves the caret. `shares` publishes the Share menu's destinations and stages the shares waiting
/// for Hermes. `look light|dark|system` sets the app's appearance for the run, without touching the
/// Appearance setting; `light+contrast` and `dark+contrast` add the palette's Increase Contrast
/// colors (`MacDebugLook`). `result <command>` runs a result command (`openResult`,
/// `returnToSource`, `detachResultTab`, `copyGatewayPath`, `closeTab`, `escape`) in the first chat
/// window; `result state` logs the windows and detached tabs, `result focuschat` makes the first
/// chat window the one in front, `result closechat` closes the chat window (a detached tab's stale
/// source), `result detachedfront` brings the detached tab's window in front and `result
/// detachedframe <width> <height>` sizes that window. The Version History window: `history frame
/// <width> <height>` resizes it, `history scroll <points>` scrolls its page that far down, and
/// `history` logs how far down the page is. `snapshot <file>` draws the chats window into a PNG
/// from inside the app, which needs no screen recording permission and works on another Space or a
/// locked screen.
/// Each step logs `HERMES_MAC_DRIVE` with its result and the Settings window's title, which is the
/// page it shows, to `-HERMES_MAC_DRIVE_LOG <file>` too when it's given.
///
/// The freeze scenarios (docs/development.md, Hangs) mark each step in the hang log
/// (`-HERMES_HANG_LOG`): `mark <text>`; `mode chats|bots` (the sidebar's list); `scroll sidebar
/// <points/s> <rounds>` (the sidebar's list from the top to the bottom and back);
/// `cycle <rounds> <target>,<target>…` (opens each in turn and stays 4 s: `chat:<id>`,
/// `chat:#<n>` the n-th chat in the list, `bot:<name>`, `bot:#<n>`, `group:<id>`, `group:#<n>`;
/// each switch logs `switch <previous> → <target> in <ms> ms`, to its first committed frame);
/// `gateways <rounds> <seconds> <name>,<name>…` switches the window between gateways on this Mac the
/// same way, timed and logged like `cycle`;
/// `burst <count> <seconds>` (the mock backend sends that many messages across chats, through
/// `/api/mock/burst`); `sleepwake <seconds>` (the Mac's sleep as the app hears it: the sleep
/// notice, the mock's sockets cut for that long, then the wake notice). The mock calls go to
/// `-HERMES_BOOTSTRAP_BACKEND` on this Mac only, with `-HERMES_MOCK_TOKEN`, the mock's `--token`.
/// `window` logs whether the chats window is on screen, which a run needs to mean anything.
/// `sidebarlists` logs each of the sidebar's lists: hidden or shown, its rows, where it's scrolled,
/// whether Tab, a click or VoiceOver can reach it; `sidebarat <points>` scrolls the shown one to
/// that far from its top.
@MainActor
enum MacDebugDriver {
    static func runIfAsked(router: WindowRouter, app: AppModel, workspace: () -> BotWorkspace?) async {
        guard let script = UserDefaults.standard.string(forKey: "HERMES_MAC_DRIVE") else { return }
        for step in script.split(separator: ";").map({ $0.trimmingCharacters(in: .whitespaces) }) where !step.isEmpty {
            let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
            let argument = parts.count > 1 ? parts[1] : ""
            var result = "ok"
            switch parts[0] {
            case "wait":
                try? await Task.sleep(for: .seconds(Double(argument) ?? 1))
            case "press":
                result = press(argument)
            case "key":
                result = key(argument)
            case "dump":
                if let window = settingsWindow { dump(window, depth: 0) }
            case "maindump":
                if let window = mainWindow { dump(window, depth: 0) } else { result = "no chats window" }
            case "click":
                result = clickTopButton()
            case "tap":
                result = tap(argument)
            case "maintap":
                result = tap(argument, in: mainWindow)
            case "rightmenu":
                result = rightMenu(argument, in: mainWindow)
            case "focusreply":
                result = focusReply(in: mainWindow)
            case "firstresponder":
                result = mainWindow?.firstResponder.map { "\(type(of: $0))" } ?? "none"
            case "quotedreply":
                let quotes = workspace()?.currentConversation.replyingTo.passages.map(\.quote) ?? []
                result = quotes.isEmpty ? "empty" : quotes.joined(separator: " | ")
            case "replyax":
                result = replyAccessibility(in: mainWindow)
            case "selectwords":
                result = selectWords(argument, in: mainWindow)
            case "hscroll":
                result = horizontalScroll(argument, in: mainWindow)
            case "replyrect":
                result = replyRects(in: mainWindow)
            case "sheettap":
                result = tap(argument, in: mainWindow?.attachedSheet)
            case "tabs":
                result = tabs()
            case "frame":
                result = frame(argument)
            case "menu":
                result = menu(argument)
            case "item":
                result = item(argument)
            case "mainkey":
                result = mainKey(argument)
            case "sidebar":
                // What the sidebar button, ⌃⌘S and View > Show Sidebar call: a locked screen
                // leaves no key window, so the menu item is disabled and a click is swallowed.
                router.toggleSidebar()
                result = router.layout.showsSidebar ? "shown" : "put away"
            case "maintabs":
                result = mainToolbarItems()
            case "select":
                result = select(argument, in: workspace())
            case "toolbar":
                if let frame = settingsWindow?.contentView?.superview { dumpToolbar(frame, depth: 0) }
            case "views":
                if let view = settingsWindow?.contentView { dumpViews(view, depth: 0) }
            case "palettekey":
                result = paletteKey(argument)
            case "palettetype":
                result = paletteType(argument)
            case "paletteopen":
                // What ⌘K does in the first window, whose menu item an off-Space app leaves
                // disabled.
                router.showsSearchPalette = true
            case "paletteblur":
                result = paletteField.map { $0.window?.makeFirstResponder(nil) == true ? "blurred" : "refused" } ?? "no palette"
            case "palette":
                result = paletteDump()
            case "mark":
                HangLog.shared.mark(argument)
                result = "ok pid=\(ProcessInfo.processInfo.processIdentifier)"
            case "window":
                // A covered window or one on another Space draws no frames, so a run there measures nothing.
                result = mainWindow.map { window in
                    let shown = window.occlusionState.contains(.visible) ? "visible" : "covered"
                    return "\(shown), \(window.isOnActiveSpace ? "this Space" : "another Space"), \(NSApp.isActive ? "app active" : "app behind")"
                } ?? "no chats window"
            case "selection":
                result = selectionState(in: workspace())
            case "mode":
                result = mode(argument, in: workspace())
            case "scroll":
                result = await scroll(argument)
            case "sidebarlists":
                result = sidebarLists()
            case "sidebarat":
                result = sidebarAt(argument)
            case "search":
                // What typing in the sidebar's search field does; no argument clears it.
                if let workspace = workspace() {
                    workspace.searchText = argument
                    result = argument.isEmpty ? "cleared" : "searching"
                } else {
                    result = "no workspace"
                }
            case "cycle":
                result = await cycle(argument, in: workspace())
            case "cyclefast":
                result = await cycleFast(argument, in: workspace())
            case "gateways":
                result = await cycleGateways(argument, app: app, window: router.windowID)
            case "botcache":
                result = botCacheState(in: workspace())
            case "deletebotchat":
                result = await deleteBotChat(argument, in: workspace())
            case "botprobe":
                result = await probeBotIsolation(argument, in: workspace())
            case "inspector":
                result = inspectorAction(argument, in: workspace())
            case "mutefor":
                result = muteFor(argument, in: workspace())
            case "mutestate":
                result = muteState(argument, in: workspace())
            case "burst":
                result = await burst(argument)
            case "sleepwake":
                result = await sleepWake(argument)
            case "badge":
                result = badge(argument)
            case "talk":
                result = talk(argument)
            case "mute":
                result = mute(argument, in: workspace())
            case "unread", "read":
                result = mark(argument, unread: parts[0] == "unread", in: workspace())
            case "remove":
                result = remove(argument, in: app)
            case "stopnotifications":
                result = stopNotifications(argument, in: app)
            case "setup":
                result = await setUp(argument, in: app)
            case "checkagain":
                result = checkAgain(argument, in: app)
            case "push":
                result = pushState(in: app)
            case "send":
                // Types the text into the open chat and sends it, as Return would.
                if let conversation = workspace()?.currentConversation {
                    conversation.draft = argument
                    conversation.send()
                    result = "sent"
                } else {
                    result = "no workspace"
                }
            case "runtime":
                // The open chat's session on the backend socket, which a resume can move.
                result = workspace()?.currentConversation.runtimeSessionID ?? "none"
            case "shares":
                // What Hermes does with the Share menu's folder as it resigns and becomes active:
                // publishes the destinations, then stages any share waiting there (composer.md §8.6).
                ShareInbox.shared.syncCatalog(from: app)
                ShareInbox.shared.drainPending(in: app)
            case "look":
                result = await look(argument)
            case "snapshot":
                result = snapshot(argument)
            case "result":
                result = argument == "detachedfront" ? MacResultWindows.shared.debugFocusDetached() : MacResultWindows.shared.debugPerform(argument)
            case "edittype":
                result = await editType(argument)
            case "editcaret":
                result = editCaret(argument)
            case "history":
                result = history(argument)
            default:
                result = "unknown step"
            }
            log("\(step) → \(result) · window: \(settingsWindow?.title ?? "none")")
        }
        log("done")
    }

    /// `look light|dark|light+contrast|dark+contrast|system`: the app's appearance for this run
    /// only, so one run can show a page every way. It writes nothing to the Appearance setting.
    private static func look(_ name: String) async -> String {
        switch name {
        case "light": await MacDebugLook.apply(.aqua, increasesContrast: false)
        case "dark": await MacDebugLook.apply(.darkAqua, increasesContrast: false)
        case "light+contrast": await MacDebugLook.apply(.aqua, increasesContrast: true)
        case "dark+contrast": await MacDebugLook.apply(.darkAqua, increasesContrast: true)
        case "system": await MacDebugLook.apply(nil, increasesContrast: false)
        default: return "look needs light, dark, light+contrast, dark+contrast or system"
        }
        return "now \(name)"
    }

    /// `talk close|miniaturize|minimise|show|end|hide` does what the call window's close button
    /// (or ⌘W), its minimize button, Type Instead, the pill or Show Call, End Call and ⌘H do;
    /// `talk` alone logs where the call shows (docs/voice.md §4.5).
    private static func talk(_ action: String) -> String {
        let center = TalkCenter.shared
        let window = TalkWindowDriver.shared.callWindow
        switch action {
        case "close", "miniaturize":
            guard let window, window.isVisible, !window.isMiniaturized else { return "no call window on screen" }
            if action == "close" { window.performClose(nil) } else { window.miniaturize(nil) }
            return "asked"
        case "minimise":
            center.isExpanded = false
            return "asked"
        case "show":
            center.show()
            return "asked"
        case "end":
            center.end()
            center.cancelPending()
            return "asked"
        case "hide":
            NSApp.hide(nil)
            return "asked"
        case "audio":
            // What "Audio & Voice…" in the menu bar item does: the call's Audio opens its popover.
            guard center.session != nil else { return "no call" }
            center.wantsAudioSheet = true
            return "asked"
        case "":
            let call = center.session != nil ? "live" : center.pendingCall != nil ? "waiting" : "none"
            let shown = window.map { window in
                window.isMiniaturized ? "in the Dock" : window.isVisible
                    ? (window.isOnActiveSpace ? "on screen" : "on another Space") : "closed"
            } ?? "never opened"
            let plan = TalkWindowDriver.shared.plan
            return "call \(call), \(center.isExpanded ? "expanded" : "minimised"), window \(shown), "
                + "pill host \(plan.pillHostOnScreen ? "on screen" : "none"), shows window \(plan.showsCallWindow)"
        default:
            return "unknown talk step"
        }
    }

    /// `badge needsYou|unreadChats`: what the Dock Badge picker's choice sets.
    private static func badge(_ mode: String) -> String {
        #if HERMES_PUSH
        guard let mode = PushShared.BadgeMode(rawValue: mode) else { return "unknown mode" }
        PushCenter.shared.badgeMode = mode
        return "counts \(mode.rawValue)"
        #else
        return "no push in this build"
        #endif
    }

    /// `mute chat:<id>|bot:<name>|group:<id>`: what Mute → Until I Turn It Back On does on that
    /// row. A target that isn't in the lists is logged, never guessed.
    private static func mute(_ target: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard let key = unreadKey(target, in: workspace) else { return "unknown target" }
        workspace.unread.mute(key, for: .untilTurnedOff)
        return workspace.unread.isMuted(key) ? "muted \(key)" : "not muted"
    }

    /// `unread <target>` and `read <target>`: what the row's Mark as Unread and Mark as Read do,
    /// for the same targets as `mute`. A group chat's menu has no Mark as Unread, so neither does this.
    private static func mark(_ target: String, unread: Bool, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard let key = unreadKey(target, in: workspace) else { return "unknown target" }
        if unread, target.hasPrefix("group:") { return "refused: a group chat has no Mark as Unread" }
        if unread { workspace.unread.markUnread(key) } else { workspace.unread.markRead(key) }
        return "\(unread ? "marked unread" : "marked read") \(key)"
    }

    /// The unread store's key for a `chat:<id>`, `bot:<name>` or `group:<id>` in the lists.
    private static func unreadKey(_ target: String, in workspace: BotWorkspace) -> String? {
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        switch parts[0] {
        case "chat":
            let session = workspace.session(forKey: parts[1]) ?? workspace.sessions.first { $0.id == parts[1] }
            return session?.stableID
        case "botchat":
            guard let (name, id) = resolveBotChat(parts[1], in: workspace) else { return nil }
            return BotChats.key(name, chatID: id)
        case "bot":
            let bots = (workspace.roster?.visibleBots ?? []) + (workspace.roster?.hiddenBots ?? [])
            return bots.contains(where: { $0.name == parts[1] }) ? UnreadStore.botKey(parts[1]) : nil
        case "group":
            let rooms = workspace.roster?.groupRooms.rooms ?? []
            return rooms.contains(where: { $0.id == parts[1] }) ? UnreadStore.groupKey(parts[1]) : nil
        default:
            return nil
        }
    }

    /// `remove gateway <name>`: what Remove does once its alert is confirmed. Only a gateway on
    /// this Mac, so a drive aimed at the shared Hermes Dev preferences can't remove a real one.
    private static func remove(_ argument: String, in app: AppModel) -> String {
        guard argument.hasPrefix("gateway ") else { return "remove needs gateway <name>" }
        let name = String(argument.dropFirst("gateway ".count))
        guard let bot = app.bots.first(where: { $0.name == name }) else { return "no gateway named that" }
        guard let host = bot.baseURL.host(), ["127.0.0.1", "localhost", "::1"].contains(host) else {
            return "refused: not a gateway on this Mac"
        }
        do {
            try app.removeBot(bot.id)
            return "removed"
        } catch {
            return "failed: \((error as NSError).domain) \((error as NSError).code)"
        }
    }

    /// `stopnotifications gateway <name>`: what Stop Notifications on the gateway's notification page
    /// does once confirmed. Only a gateway on this Mac, for the same reason as `remove`.
    private static func stopNotifications(_ argument: String, in app: AppModel) -> String {
        #if HERMES_PUSH
        guard argument.hasPrefix("gateway ") else { return "stopnotifications needs gateway <name>" }
        let name = String(argument.dropFirst("gateway ".count))
        guard let bot = app.bots.first(where: { $0.name == name }) else { return "no gateway named that" }
        guard let host = bot.baseURL.host(), ["127.0.0.1", "localhost", "::1"].contains(host) else {
            return "refused: not a gateway on this Mac"
        }
        guard let workspace = app.workspaces[bot.id] else { return "no workspace" }
        PushCenter.shared.stopNotifications(from: workspace)
        return "stopped"
        #else
        return "no push in this build"
        #endif
    }

    /// `setup gateway <name>`: what Set Up… on that gateway's notification row does once its sheet
    /// opens (it clears a stop and checks again), without the sheet. For a gateway on this Mac only.
    private static func setUp(_ argument: String, in app: AppModel) async -> String {
        #if HERMES_PUSH
        guard argument.hasPrefix("gateway ") else { return "setup needs gateway <name>" }
        let name = String(argument.dropFirst("gateway ".count))
        guard let bot = app.bots.first(where: { $0.name == name }) else { return "no gateway named that" }
        guard let host = bot.baseURL.host(), ["127.0.0.1", "localhost", "::1"].contains(host) else {
            return "refused: not a gateway on this Mac"
        }
        PushCenter.shared.resumeNotifications(bot.id)
        await PushCenter.shared.recheck(bot.id)
        return "checked again"
        #else
        return "no push in this build"
        #endif
    }

    /// `checkagain gateway <name>`: what Check Again on that gateway's notification row does. It
    /// returns at once; `push` steps after it show the row's states. For a gateway on this Mac only.
    private static func checkAgain(_ argument: String, in app: AppModel) -> String {
        #if HERMES_PUSH
        guard argument.hasPrefix("gateway ") else { return "checkagain needs gateway <name>" }
        let name = String(argument.dropFirst("gateway ".count))
        guard let bot = app.bots.first(where: { $0.name == name }) else { return "no gateway named that" }
        guard let host = bot.baseURL.host(), ["127.0.0.1", "localhost", "::1"].contains(host) else {
            return "refused: not a gateway on this Mac"
        }
        PushCenter.shared.checkAgain(bot.id)
        return "asked"
        #else
        return "no push in this build"
        #endif
    }

    /// `push`: each gateway's notification row state, whether it's stopped, the badge's count and
    /// what the Dock shows, so a run can read them without a screenshot.
    private static func pushState(in app: AppModel) -> String {
        #if HERMES_PUSH
        let center = PushCenter.shared
        let rows = app.bots.map { bot in
            let state = center.gatewayStates[bot.id].map { "\($0)" } ?? "none"
            return "\(bot.name): \(state)\(center.shared.isPushStopped(appID: bot.id) ? " (stop kept)" : "")"
        }
        return "\(rows.joined(separator: ", ")) · badge \(center.shared.badge) · Dock \"\(NSApp.dockTile.badgeLabel ?? "")\""
        #else
        return "no push in this build"
        #endif
    }

    /// `select group:<id>` or `select bot:<name>`: what a click on that sidebar row does, so a chat
    /// can be left and opened again in one launch. `select bots` goes back to the Bots home and its
    /// tiles, as `-HERMES_OPEN bots` opens it.
    private static func select(_ target: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        if target == "bots" {
            workspace.selection = nil
        } else if target.hasPrefix("chat:") {
            return open(target, in: workspace) ? "selected" : "chat not found"
        } else if target.hasPrefix("group:") {
            workspace.selection = .group(String(target.dropFirst(6)))
        } else if target.hasPrefix("botchat:") {
            guard let (name, id) = resolveBotChat(String(target.dropFirst(8)), in: workspace) else {
                return "botchat not found"
            }
            workspace.selection = .botChat(name, id)
        } else if target.hasPrefix("bot:") {
            workspace.selection = .bot(String(target.dropFirst(4)))
        } else {
            return "unknown target"
        }
        workspace.sidebarMode = .bots
        return "selected"
    }

    /// `selection`: the selected row, its place in the sidebar's order and whether its row reads
    /// as lit, so a run can tell a selection that moved from a row that didn't redraw.
    private static func selectionState(in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        let item = workspace.selection
        let index = item.flatMap { workspace.sidebarOrder.firstIndex(of: $0) }
        return "\(item.map { "\($0)" } ?? "none") · row \(index.map(String.init) ?? "not listed") of \(workspace.sidebarOrder.count) · lit \(workspace.selected.isSelected(item))"
    }

    private static func mode(_ name: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard let mode = SidebarMode(rawValue: name) else { return "unknown mode" }
        workspace.sidebarMode = mode
        return name
    }

    /// `scroll sidebar 2000 3`: the sidebar's list at that speed, top to bottom and back, that many times.
    private static func scroll(_ argument: String) async -> String {
        let words = argument.split(separator: " ")
        guard words.first == "sidebar", let window = mainWindow else { return "scroll sidebar needs the chats window" }
        let speed = words.count > 1 ? Double(words[1]) ?? 2000 : 2000
        let rounds = words.count > 2 ? Int(words[2]) ?? 3 : 3
        await ScrollRun.shared.scrollSidebar(in: window, speed: speed, rounds: rounds)
        return "scrolled"
    }

    /// `cycle 3 chat:#0,bot:#1,group:#0`: what a click on each row does, in turn, staying 4 s on each,
    /// with the hang log marked as each opens and as it's left.
    private static func cycle(_ argument: String, in workspace: BotWorkspace?) async -> String {
        guard let workspace else { return "no workspace" }
        let words = argument.split(separator: " ", maxSplits: 1).map(String.init)
        guard words.count == 2, let rounds = Int(words[0]) else { return "cycle needs rounds and targets" }
        let targets = words[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var missed: [String] = []
        var previous: String?
        for round in 1...max(rounds, 1) {
            for target in targets {
                let start = CACurrentMediaTime()
                guard open(target, in: workspace) else {
                    if round == 1 { missed.append(target) }
                    continue
                }
                timeSwitch(from: previous, to: target, startedAt: start)
                previous = target
                HangLog.shared.mark("cycle \(round): open \(target)")
                try? await Task.sleep(for: .seconds(4))
                HangLog.shared.mark("cycle \(round): settled \(target)")
            }
        }
        return missed.isEmpty ? "cycled" : "cycled, not found: \(missed.joined(separator: ","))"
    }

    /// `cyclefast <rounds> <seconds> <target>,<target>…`: like `cycle` with a configurable dwell
    /// (supports `botchat:<name>/#<n>` and `botchat:<name>/<id>` for LRU stress runs).
    private static func cycleFast(_ argument: String, in workspace: BotWorkspace?) async -> String {
        guard let workspace else { return "no workspace" }
        let words = argument.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3, let rounds = Int(words[0]), let dwell = Double(words[1]) else {
            return "cyclefast needs rounds seconds targets"
        }
        let targets = words[2].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var missed: [String] = []
        var previous: String?
        var switches = 0
        for round in 1...max(rounds, 1) {
            for target in targets {
                let start = CACurrentMediaTime()
                guard open(target, in: workspace) else {
                    if round == 1 { missed.append(target) }
                    continue
                }
                switches += 1
                timeSwitch(from: previous, to: target, startedAt: start)
                previous = target
                try? await Task.sleep(for: .seconds(max(dwell, 0.2)))
            }
        }
        let convs = workspace.debugLoadedConversationsCount
        let botConvs = workspace.roster?.loadedChatConversations.count ?? 0
        let summary = "cycled \(switches) switches · workspace=\(convs) botOtherChats=\(botConvs)"
        return missed.isEmpty ? summary : "\(summary), not found: \(missed.joined(separator: ","))"
    }

    private static func resolveBotChat(_ spec: String, in workspace: BotWorkspace) -> (name: String, id: String)? {
        let parts = spec.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, let roster = workspace.roster else { return nil }
        let name = parts[0]
        let selector = parts[1]
        if selector.hasPrefix("#"), let place = Int(selector.dropFirst()) {
            let chats = roster.chats(of: name)
            guard chats.indices.contains(place) else { return nil }
            return (name, chats[place].id)
        }
        return (name, selector)
    }

    /// Guards Debug commands that read or mutate mock workspace state: refuses any saved real or
    /// nonlocal gateway, or any gateway whose origin does not match `-HERMES_BOOTSTRAP_*`.
    private static func isLocalMock(_ workspace: BotWorkspace) -> Bool {
        let defaults = UserDefaults.standard
        let bootstrapGateway = defaults.string(forKey: "HERMES_BOOTSTRAP_URL").flatMap(URL.init(string:))
        let bootstrapBackend = defaults.string(forKey: "HERMES_BOOTSTRAP_BACKEND").flatMap(URL.init(string:))
        let mockToken = defaults.string(forKey: "HERMES_MOCK_TOKEN")
        return LocalMockGuard.allows(
            gatewayURL: workspace.bot.baseURL,
            backendURL: workspace.bot.backend?.url,
            bootstrapGatewayURL: bootstrapGateway,
            bootstrapBackendURL: bootstrapBackend,
            mockToken: mockToken
        )
    }

    private static func botCacheState(in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        guard let roster = workspace.roster else { return "no workspace" }
        let otherKeys = roster.loadedChatConversations.keys.sorted()
        let listed = roster.chats(of: "researcher").count
        return "workspace=\(workspace.debugLoadedConversationsCount) botOtherChats=\(otherKeys.count) researcherListed=\(listed) keys=[\(otherKeys.joined(separator: ","))]"
    }

    private static func deleteBotChat(_ spec: String, in workspace: BotWorkspace?) async -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        guard let roster = workspace.roster else { return "no workspace" }
        guard let (name, id) = resolveBotChat(spec, in: workspace) else { return "botchat not found" }
        let wasCached = roster.loadedChatConversations[BotChats.key(name, chatID: id)] != nil
        do {
            try await roster.deleteChat(name, id: id)
            return "deleted \(name)/\(id) (wasCached=\(wasCached))"
        } catch let error as NSError {
            return "delete failed \(name)/\(id) (wasCached=\(wasCached)): \(error.domain) \(error.code)"
        }
    }

    /// Drives single-Bot mutations on `target` (default `researcher`) while counting actual
    /// SwiftUI `BotInboxRow` and `BotTile` body evaluations across every Bot.
    private static func probeBotIsolation(_ argument: String, in workspace: BotWorkspace?) async -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        guard let roster = workspace.roster else { return "no workspace" }
        let target = argument.isEmpty ? "researcher" : argument
        let key = UnreadStore.botKey(target)
        var lines: [String] = []
        BotRenderProbe.isEnabled = true
        defer { BotRenderProbe.isEnabled = false }

        func measure(_ label: String, _ mutate: () -> Void) async {
            try? await Task.sleep(for: .milliseconds(250))
            BotRenderProbe.reset()
            mutate()
            try? await Task.sleep(for: .milliseconds(350))
            let rows = BotRenderProbe.rowCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            let tiles = BotRenderProbe.tileCounts.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
            lines.append("\(label)[rows:{\(rows)} tiles:{\(tiles)}]")
        }

        // First on Bots home (shows both sidebar BotInboxRow and grid BotTile simultaneously).
        workspace.sidebarMode = .bots
        workspace.selection = nil
        try? await Task.sleep(for: .milliseconds(600))

        await measure("mute") { workspace.unread.mute(key, for: .untilTurnedOff) }
        await measure("unmute") { workspace.unread.unmute(key) }
        await measure("photo") { roster.debugMutateForProbe(bot: target, kind: "photo") }
        await measure("chats") { roster.debugMutateForProbe(bot: target, kind: "chats") }
        await measure("active") { roster.debugMutateForProbe(bot: target, kind: "active") }
        await measure("profile") { roster.debugMutateForProbe(bot: target, kind: "profile") }
        await measure("version") { roster.debugMutateForProbe(bot: target, kind: "version") }
        // Clean up the probe chat entry so the sidebar returns to its mock state.
        roster.debugMutateForProbe(bot: target, kind: "chats")
        return lines.joined(separator: " | ")
    }

    /// `inspector browser|screen|page <url>|close|close-all`: drives real Inspector tabs on the
    /// open chat for local-mock stress and leak verification.
    private static func inspectorAction(_ argument: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        let conversation = workspace.currentConversation
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        let action = parts.first ?? ""
        switch action {
        case "browser":
            let inspector = conversation.inspector
            inspector.open(.browser)
            return "inspector browser tabs=\(inspector.tabs.count) open=\(inspector.isPresented)"
        case "screen":
            let inspector = conversation.inspector
            inspector.open(.screen)
            return "inspector screen tabs=\(inspector.tabs.count) open=\(inspector.isPresented)"
        case "page":
            let raw = parts.count > 1 ? parts[1] : ""
            guard let url = URL(string: raw), LocalMockGuard.isLoopback(url) else {
                return "refused: page url must be local"
            }
            let inspector = conversation.inspector
            inspector.openPage(url: url.absoluteString, label: "Mock")
            return "inspector page tabs=\(inspector.tabs.count) open=\(inspector.isPresented)"
        case "close":
            guard let inspector = conversation.inspectorIfLoaded else { return "inspector not loaded" }
            inspector.closeSelected()
            if inspector.tabs.isEmpty, inspector.isPresented { inspector.toggle() }
            return "inspector closed tabs=\(inspector.tabs.count) open=\(inspector.isPresented)"
        case "close-all":
            guard let inspector = conversation.inspectorIfLoaded else { return "inspector not loaded" }
            for tab in inspector.tabs { inspector.close(tab.id) }
            if inspector.isPresented { inspector.toggle() }
            return "inspector closed-all tabs=\(inspector.tabs.count) open=\(inspector.isPresented)"
        default:
            return "unknown inspector action"
        }
    }

    /// `mutefor <target> <seconds>`: sets a short timed mute and saves synchronously so a relaunch
    /// check can observe restored expiry without another mute action.
    private static func muteFor(_ argument: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        let parts = argument.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let seconds = Double(parts[1]), seconds > 0, seconds <= 3600 else {
            return "mutefor needs <target> <seconds>"
        }
        guard let key = unreadKey(parts[0], in: workspace) else { return "unknown target" }
        workspace.unread.debugMute(key, forSeconds: seconds)
        return "muted \(key) for \(seconds)s"
    }

    /// `mutestate <target>`: reports the row slot's `isMuted`, `unread.isMuted(key)`, and menu end
    /// (`unread.mutes.end(of: key)`), so a relaunch check proves both the row and its menu update.
    private static func muteState(_ target: String, in workspace: BotWorkspace?) -> String {
        guard let workspace else { return "no workspace" }
        guard isLocalMock(workspace) else { return "refused: not a local mock workspace" }
        guard let key = unreadKey(target, in: workspace) else { return "unknown target" }
        let slotMuted = workspace.unread.slot(for: key).isMuted
        let apiMuted = workspace.unread.isMuted(key)
        let menuShowsUnmute = workspace.unread.mutes.end(of: key) != nil
        return "key=\(key) slotMuted=\(slotMuted) apiMuted=\(apiMuted) menuUnmute=\(menuShowsUnmute)"
    }

    /// `gateways <rounds> <seconds> <name>,<name>…`: what choosing each gateway in the sidebar's
    /// gateway menu does, in turn, staying that long on each, timed like `cycle` as
    /// `switch gateway:<previous> → gateway:<name> in <ms> ms`. Only gateways on this Mac.
    private static func cycleGateways(_ argument: String, app: AppModel, window: UUID) async -> String {
        let words = argument.split(separator: " ", maxSplits: 2).map(String.init)
        guard words.count == 3, let rounds = Int(words[0]), let dwell = Double(words[1]) else {
            return "gateways needs rounds seconds names"
        }
        var gateways: [BotConfiguration] = []
        for name in words[2].split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            guard let bot = app.bots.first(where: { $0.name == name }) else { return "no gateway named \(name)" }
            guard let host = bot.baseURL.host(), ["127.0.0.1", "localhost", "::1"].contains(host) else {
                return "refused: not a gateway on this Mac"
            }
            gateways.append(bot)
        }
        var previous = app.gatewayID(in: window).flatMap { id in app.bots.first { $0.id == id } }.map { "gateway:\($0.name)" }
        for round in 1...max(rounds, 1) {
            for bot in gateways {
                let target = "gateway:\(bot.name)"
                let start = CACurrentMediaTime()
                app.select(bot.id, in: window)
                timeSwitch(from: previous, to: target, startedAt: start)
                previous = target
                HangLog.shared.mark("gateways \(round): open \(target)")
                try? await Task.sleep(for: .seconds(max(dwell, 0.2)))
            }
        }
        return "cycled \(gateways.count * max(rounds, 1)) gateway switches"
    }

    /// Logs how long a switch took as the person sees it: from the moment the drive makes it to
    /// the end of the first display cycle that commits after it, as `switch <previous> → <target>
    /// in <ms> ms`, with both ends in the hang log's time. The end is a one-shot observer of the
    /// main run loop going to wait, ordered just after Core Animation's commit observer
    /// (2000000), whose commit runs AppKit's display cycle: the window's layout, its toolbar and
    /// its drawing. A `CATransaction` completion block would wait for the switch's animations to
    /// finish as well, so it would time them rather than the frame.
    private static func timeSwitch(from previous: String?, to target: String, startedAt start: CFTimeInterval) {
        let afterCommit: CFIndex = 2_000_001
        let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, afterCommit) { _, _ in
            let end = CACurrentMediaTime()
            MainActor.assumeIsolated {
                let line = String(format: "switch %@ → %@ in %.1f ms (start=%.0fms end=%.0fms)", previous ?? "none", target,
                                  (end - start) * 1000, HangLog.shared.milliseconds(at: start), HangLog.shared.milliseconds(at: end))
                log(line)
                HangLog.shared.mark(line)
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private static func open(_ target: String, in workspace: BotWorkspace) -> Bool {
        let parts = target.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return false }
        // `#<n>` picks by place in the list, so a scenario needs no ids from the mock.
        let place = parts[1].hasPrefix("#") ? Int(parts[1].dropFirst()) : nil
        switch parts[0] {
        case "chat":
            let session: HermesSession?
            if let place {
                session = workspace.sessions.indices.contains(place) ? workspace.sessions[place] : nil
            } else {
                session = workspace.session(forKey: parts[1]) ?? .opened(id: parts[1])
            }
            guard let session else { return false }
            workspace.sidebarMode = .chats
            workspace.open(session)
        case "botchat":
            guard let (name, id) = resolveBotChat(parts[1], in: workspace) else { return false }
            workspace.sidebarMode = .bots
            workspace.selection = .botChat(name, id)
        case "bot":
            let bots = workspace.roster?.visibleBots ?? []
            let name = place.map { bots.indices.contains($0) ? bots[$0].name : "" } ?? parts[1]
            guard !name.isEmpty else { return false }
            workspace.sidebarMode = .bots
            workspace.selection = .bot(name)
        case "group":
            let rooms = workspace.roster?.groupRooms.rooms ?? []
            let id = place.map { rooms.indices.contains($0) ? rooms[$0].id : "" } ?? parts[1]
            guard !id.isEmpty else { return false }
            workspace.sidebarMode = .bots
            workspace.selection = .group(id)
        default:
            return false
        }
        return true
    }

    /// `burst 50 5`: the mock backend sends 50 messages across chats within 5 s.
    private static func burst(_ argument: String) async -> String {
        let numbers = argument.split(separator: " ").compactMap { Double($0) }
        let count = numbers.first ?? 50
        let seconds = numbers.count > 1 ? numbers[1] : 5
        HangLog.shared.mark("burst: \(Int(count)) messages in \(Int(seconds)) s")
        let answer = await mock("/api/mock/burst", ["count": count, "seconds": seconds])
        // The mock answers at once; the messages arrive over the next `seconds`.
        try? await Task.sleep(for: .seconds(seconds + 1))
        HangLog.shared.mark("burst: sent")
        return answer
    }

    /// `sleepwake 30`: the notices `AppModel.watchSleep` hears around a real sleep, posted where it
    /// listens, with the mock's sockets cut in between, as a sleeping Mac's are.
    private static func sleepWake(_ argument: String) async -> String {
        let seconds = Double(argument) ?? 30
        let center = NSWorkspace.shared.notificationCenter
        HangLog.shared.mark("sleepwake: going to sleep")
        center.post(name: NSWorkspace.willSleepNotification, object: NSWorkspace.shared)
        let answer = await mock("/api/mock/drop-sockets", ["outage": seconds])
        try? await Task.sleep(for: .seconds(seconds))
        HangLog.shared.mark("sleepwake: woke")
        center.post(name: NSWorkspace.didWakeNotification, object: NSWorkspace.shared)
        try? await Task.sleep(for: .seconds(10))
        HangLog.shared.mark("sleepwake: 10 s after waking")
        return answer
    }

    /// A mock backend's control call. Only a backend on this Mac: these steps never reach a real one.
    private static func mock(_ path: String, _ body: [String: Double]) async -> String {
        guard let base = UserDefaults.standard.string(forKey: "HERMES_BOOTSTRAP_BACKEND").flatMap(URL.init(string:)),
              base.host() == "127.0.0.1", let token = UserDefaults.standard.string(forKey: "HERMES_MOCK_TOKEN")
        else { return "needs -HERMES_BOOTSTRAP_BACKEND on 127.0.0.1 and -HERMES_MOCK_TOKEN" }
        var request = URLRequest(url: base.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            return "mock \(status) \(String(decoding: data.prefix(200), as: UTF8.self))"
        } catch let error as NSError {
            return "mock failed (\(error.domain) \(error.code))"
        }
    }

    private static var settingsWindow: NSWindow? {
        NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.localizedCaseInsensitiveContains("settings") == true }
    }

    /// Toolbar items (the Settings tabs) are in the window's accessibility tree. SwiftUI builds
    /// its content's tree only for an assistive client, so in-page controls use `tap` or `click`.
    /// A tab's press reports "refused" while it switches.
    private static func press(_ label: String) -> String {
        for window in NSApp.windows where window.isVisible {
            if let element = find(label, in: window, depth: 0), element.accessibilityRole() == .button {
                return element.accessibilityPerformPress() ? "pressed" : "refused"
            }
        }
        return "not found"
    }

    /// `click top-button`: the topmost AppKit button in the Settings window's content, clicked
    /// as the mouse would (`performClick`). A page's in-page back button is the topmost one.
    private static func clickTopButton() -> String {
        guard let content = settingsWindow?.contentView else { return "no Settings window" }
        var buttons: [NSControl] = []
        func collect(_ view: NSView) {
            if let control = view as? NSControl, !(view is NSScroller) { buttons.append(control) }
            view.subviews.forEach(collect)
        }
        collect(content)
        guard let top = buttons.max(by: { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }) else {
            return "no buttons"
        }
        top.performClick(nil)
        return "clicked \(type(of: top)) at \(top.convert(top.bounds, to: nil))"
    }

    /// `tap <x> <y>`: a click at that point of the Settings window, in points from its top left
    /// (a screenshot's pixels halved), sent to the window as the mouse would.
    private static func tap(_ point: String) -> String {
        tap(point, in: settingsWindow)
    }

    /// The largest visible window that isn't Settings: the chats.
    private static var mainWindow: NSWindow? {
        NSApp.windows.filter { $0.isVisible && $0 !== settingsWindow && $0.frame.width >= 480 }.max { $0.frame.width < $1.frame.width }
    }

    private static func tap(_ point: String, in window: NSWindow?) -> String {
        let numbers = point.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2, let window else { return "tap needs x y and a window" }
        let location = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
            ) else { return "no event" }
            window.sendEvent(event)
        }
        return "tapped \(location)"
    }

    /// `snapshot <file>`: the chats window as it draws, title bar and toolbar included, as a PNG.
    private static func snapshot(_ path: String) -> String {
        guard !path.isEmpty, let view = mainWindow?.contentView?.superview else { return "snapshot needs a file and a window" }
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return "nothing to draw" }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return "no PNG" }
        do {
            try png.write(to: URL(fileURLWithPath: path))
            return "\(bitmap.pixelsWide)×\(bitmap.pixelsHigh)"
        } catch {
            return "not written (\((error as NSError).domain) \((error as NSError).code))"
        }
    }

    /// `history frame <width> <height>`, `history scroll <points>` and `history`: the Version
    /// History window's size and its page's scroll, so a run can scroll away from a build and see
    /// whether choosing What's New… again brings it back (`docs/onboarding.md` §5.3).
    private static func history(_ argument: String) -> String {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.title == "Version History" }) else {
            return "no Version History window"
        }
        // The sidebar's list is a table; the page beside it is the widest other scroll view.
        func scrollViews(in view: NSView) -> [NSScrollView] {
            let own = (view as? NSScrollView).map { [$0] } ?? []
            return own + view.subviews.flatMap(scrollViews)
        }
        guard let page = window.contentView.map(scrollViews)?
            .filter({ !($0.documentView is NSTableView) })
            .max(by: { $0.frame.width < $1.frame.width })
        else { return "no page" }
        let words = argument.split(separator: " ")
        let numbers = words.dropFirst().compactMap { Double($0) }
        switch words.first {
        case "frame" where numbers.count == 2:
            var frame = window.frame
            frame.origin.y += frame.height - numbers[1]
            frame.size = NSSize(width: numbers[0], height: numbers[1])
            window.setFrame(frame, display: true)
        case "scroll" where numbers.count == 1:
            // Held inside the page, as a scroll wheel would be.
            var bounds = page.contentView.bounds
            bounds.origin.y = numbers[0]
            page.contentView.scroll(to: page.contentView.constrainBoundsRect(bounds).origin)
            page.reflectScrolledClipView(page.contentView)
        case nil:
            break
        default:
            return "history needs frame <width> <height>, scroll <points> or nothing"
        }
        let height = page.documentView?.frame.height ?? 0
        return "window \(Int(window.frame.width))×\(Int(window.frame.height)), page at \(Int(page.contentView.bounds.origin.y)) of \(Int(height)) pt"
    }

    /// `rightmenu <x> <y>` (or `rightmenu <x> <y> popup` or `rightmenu <x> <y> pick <title>`):
    /// asks the hit view in `window` for its secondary-click context menu (`view.menu(for:)`),
    /// lists its items, optionally pops up the real AppKit menu briefly (`popup`) to prove
    /// native menu tracking, or triggers the named item (`pick`).
    private static func rightMenu(_ argument: String, in window: NSWindow?) -> String {
        let popupMode = argument.hasSuffix(" popup")
        let trimmedArg = popupMode ? String(argument.dropLast(" popup".count)) : argument
        let pickSplit = trimmedArg.components(separatedBy: " pick ")
        let numbers = pickSplit[0].split(separator: " ").compactMap { Double($0) }
        let pickTitle = pickSplit.count > 1 ? pickSplit[1].trimmingCharacters(in: .whitespaces) : nil
        guard numbers.count == 2, let window, let content = window.contentView else {
            return "rightmenu needs x y and a window"
        }
        let location = NSPoint(x: numbers[0], y: window.frame.height - numbers[1])
        // hitTest takes a point in the receiver's superview (same convention as line 1363).
        let rawHit = content.hitTest(content.superview?.convert(location, from: nil) ?? location)
        var hit = rawHit
        // Mirror NSWindow.sendEvent(.rightMouseDown): when the hit falls inside a ReplyNSTextView
        // (including its hosted prose subviews), re-evaluate through ReplyNSTextView's
        // secondary-click hit test.
        var ancestor = hit
        while let view = ancestor {
            if let replyView = view as? ReplyNSTextView {
                hit = replyView.secondaryClickHitTest(atWindowPoint: location)
                break
            }
            ancestor = view.superview
        }
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ) else { return "no event" }
        var candidate = hit
        while let view = candidate {
            if let menu = view.menu(for: event) {
                let items = menu.items.map { item -> String in
                    if item.isSeparatorItem { return "—" }
                    let shortcut = item.keyEquivalent.isEmpty ? "" : " " + shortcutText(item)
                    return item.title + shortcut + (item.isEnabled ? "" : " (disabled)")
                }
                if popupMode {
                    var began = false
                    var ended = false
                    let beginObs = NotificationCenter.default.addObserver(
                        forName: NSMenu.didBeginTrackingNotification, object: menu, queue: .main
                    ) { _ in MainActor.assumeIsolated { began = true } }
                    let endObs = NotificationCenter.default.addObserver(
                        forName: NSMenu.didEndTrackingNotification, object: menu, queue: .main
                    ) { _ in MainActor.assumeIsolated { ended = true } }
                    let cancelTimer = Timer(
                        timeInterval: 0.15, target: menu,
                        selector: #selector(NSMenu.cancelTrackingWithoutAnimation), userInfo: nil, repeats: false
                    )
                    RunLoop.main.add(cancelTimer, forMode: .common)
                    let viewPoint = view.convert(location, from: nil)
                    _ = menu.popUp(positioning: nil, at: viewPoint, in: view)
                    cancelTimer.invalidate()
                    NotificationCenter.default.removeObserver(beginObs)
                    NotificationCenter.default.removeObserver(endObs)
                    return "popup \(type(of: view)) began=\(began) ended=\(ended): " + items.joined(separator: " | ")
                }
                if let pickTitle {
                    guard let chosenIndex = menu.items.firstIndex(where: { $0.title == pickTitle }),
                          menu.items[chosenIndex].isEnabled else {
                        return "cannot pick \(pickTitle) from \(items.joined(separator: " | "))"
                    }
                    // Mirror real AppKit menu tracking order: menuDidClose runs before dispatching
                    // the chosen item's action so menu-lifetime regressions cannot hide.
                    menu.delegate?.menuDidClose?(menu)
                    menu.performActionForItem(at: chosenIndex)
                    return "picked \(pickTitle) from \(type(of: view))"
                }
                return "\(type(of: view)): " + items.joined(separator: " | ")
            }
            candidate = view.superview
        }
        return "no menu (\(hit.map { "\(type(of: $0))" } ?? "none"))"
    }

    /// `replyax`: lists every copyable block accessibility child of the visible `ReplyNSTextView`
    /// along with its custom action names (`Copy Text`, `Copy Markdown`).
    private static func replyAccessibility(in window: NSWindow?) -> String {
        guard let window, let content = window.contentView else { return "no chats window" }
        func findReply(_ view: NSView) -> ReplyNSTextView? {
            if let reply = view as? ReplyNSTextView, !reply.isHiddenOrHasHiddenAncestor, reply.bounds.height > 10 {
                return reply
            }
            for sub in view.subviews {
                if let found = findReply(sub) { return found }
            }
            return nil
        }
        guard let reply = findReply(content) else { return "no reply text view" }
        let children = (reply.accessibilityChildren() ?? []).compactMap { child -> String? in
            guard let element = child as? NSAccessibilityElement,
                  let actions = element.accessibilityCustomActions(), !actions.isEmpty else { return nil }
            let label = element.accessibilityLabel() ?? ""
            let names = actions.map(\.name).joined(separator: ", ")
            return "\(label.prefix(40)) [\(names)]"
        }
        return children.isEmpty ? "no block ax children" : children.joined(separator: " || ")
    }

    /// `focusreply`: makes the visible `ReplyNSTextView` first responder so keyboard-only block
    /// navigation (`mainkey down`, `mainkey shift+cmd+c`, `mainkey shift+cmd+r`) can be exercised
    /// without seeding focus via secondary-click.
    private static func focusReply(in window: NSWindow?) -> String {
        guard let window, let content = window.contentView else { return "no chats window" }
        func findReply(_ view: NSView) -> ReplyNSTextView? {
            if let reply = view as? ReplyNSTextView, !reply.isHiddenOrHasHiddenAncestor, reply.bounds.height > 10 {
                return reply
            }
            for sub in view.subviews {
                if let found = findReply(sub) { return found }
            }
            return nil
        }
        guard let reply = findReply(content) else { return "no reply text view" }
        let ok = window.makeFirstResponder(reply)
        return ok ? "focused ReplyNSTextView" : "refused"
    }

    /// `hscroll <dx>`: scrolls every horizontally overflowing `NSScrollView` in `window` (wide code
    /// blocks and tables) by `dx` points and reports their before/after x offsets and widths.
    private static func horizontalScroll(_ argument: String, in window: NSWindow?) -> String {
        guard let window, let content = window.contentView else { return "no chats window" }
        let dx = CGFloat(Double(argument.trimmingCharacters(in: .whitespaces)) ?? 240)
        var scrollers: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView, !scroll.isHiddenOrHasHiddenAncestor,
               let doc = scroll.documentView, doc.frame.width > scroll.contentView.bounds.width + 4 {
                scrollers.append(scroll)
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(content)
        guard !scrollers.isEmpty else { return "no horizontal scrollers" }
        let summary = scrollers.enumerated().map { idx, scroll -> String in
            let clip = scroll.contentView
            let docWidth = scroll.documentView?.frame.width ?? 0
            let beforeX = clip.bounds.origin.x
            let maxX = max(0, docWidth - clip.bounds.width)
            let targetX = min(maxX, max(0, beforeX + dx))
            clip.scroll(to: NSPoint(x: targetX, y: clip.bounds.origin.y))
            scroll.reflectScrolledClipView(clip)
            let afterX = clip.bounds.origin.x
            return "#\(idx)(doc=\(Int(docWidth)) clip=\(Int(clip.bounds.width)) x:\(Int(beforeX))->\(Int(afterX)))"
        }
        return summary.joined(separator: " | ")
    }

    private static func replyRects(in window: NSWindow?) -> String {
        guard let window, let content = window.contentView else { return "no chats window" }
        var out: [String] = ["win=\(Int(window.frame.width))x\(Int(window.frame.height)) contentFlipped=\(content.isFlipped)"]
        func walk(_ view: NSView) {
            if let reply = view as? ReplyNSTextView, !reply.isHiddenOrHasHiddenAncestor, reply.bounds.height > 4 {
                let wr = reply.convert(reply.bounds, to: nil)
                let topY = window.frame.height - wr.maxY
                let cx = wr.minX + min(50, wr.width * 0.3)
                let cy = wr.maxY - min(12, wr.height * 0.5)
                let loc = NSPoint(x: cx, y: cy)
                let raw = content.hitTest(content.superview?.convert(loc, from: nil) ?? loc)
                let ev = NSEvent.mouseEvent(
                    with: .rightMouseDown, location: loc, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )
                let directMenu = ev.flatMap { reply.menu(for: $0) }?.items.map(\.title).joined(separator: ",") ?? "nil"
                out.append("reply(\(Int(wr.minX)),\(Int(topY)),\(Int(wr.width))x\(Int(wr.height))) rawHit=\(raw.map { "\(type(of: $0))" } ?? "nil") direct=\(directMenu)")
            }
            for sub in view.subviews { walk(sub) }
        }
        walk(content)
        return out.joined(separator: " || ")
    }

    /// `selectwords <substring>`: selects the first match of `<substring>` in the visible reply
    /// text view and reports its context menu items at the selection center.
    private static func selectWords(_ substring: String, in window: NSWindow?) -> String {
        guard !substring.isEmpty, let window, let content = window.contentView else {
            return "selectwords needs text and a window"
        }
        func findReply(_ view: NSView) -> ReplyNSTextView? {
            if let reply = view as? ReplyNSTextView, !reply.isHiddenOrHasHiddenAncestor,
               (reply.string as NSString).range(of: substring).location != NSNotFound {
                return reply
            }
            for sub in view.subviews {
                if let found = findReply(sub) { return found }
            }
            return nil
        }
        guard let reply = findReply(content) else { return "no reply containing \(substring)" }
        let range = (reply.string as NSString).range(of: substring)
        window.makeFirstResponder(reply)
        reply.setSelectedRange(range)
        let selectedPlain = reply.plainText(in: range)
        let rect = reply.firstRect(forCharacterRange: range, actualRange: nil)
        guard !rect.isEmpty else {
            return "selected '\(selectedPlain)' (no rect)"
        }
        let inWindow = window.convertFromScreen(rect)
        let center = NSPoint(x: inWindow.midX, y: inWindow.midY)
        guard let event = NSEvent.mouseEvent(
            with: .rightMouseDown, location: center, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
        ), let menu = reply.menu(for: event) else {
            return "selected '\(selectedPlain)' (no menu)"
        }
        let items = menu.items.map { item -> String in
            if item.isSeparatorItem { return "—" }
            let shortcut = item.keyEquivalent.isEmpty ? "" : " " + shortcutText(item)
            return item.title + shortcut + (item.isEnabled ? "" : " (disabled)")
        }
        return "selected '\(selectedPlain)' → " + items.joined(separator: " | ")
    }

    private static func frame(_ size: String) -> String {
        let numbers = size.split(separator: " ").compactMap { Double($0) }
        guard numbers.count == 2, let window = mainWindow else { return "frame needs width height and a window" }
        var frame = window.frame
        frame.origin.y += frame.height - numbers[1]
        frame.size = NSSize(width: numbers[0], height: numbers[1])
        window.setFrame(frame, display: true)
        return "frame \(window.frame.size)"
    }

    // MARK: The File tab's editor

    /// The code editor in the chats window's Inspector.
    private static var codeEditor: CodeNSTextView? {
        func find(_ view: NSView) -> CodeNSTextView? {
            if let editor = view as? CodeNSTextView { return editor }
            for subview in view.subviews {
                if let editor = find(subview) { return editor }
            }
            return nil
        }
        return mainWindow?.contentView.flatMap(find)
    }

    /// `edittype <text>`: types the text at the caret, a character every 40 ms, as the keyboard
    /// would (through the text view's own insert, so its delegate and undo see each one).
    private static func editType(_ text: String) async -> String {
        guard let editor = codeEditor else { return "no code editor" }
        guard editor.isEditable else { return "the code editor is read only" }
        editor.window?.makeFirstResponder(editor)
        for character in text {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            try? await Task.sleep(for: .milliseconds(40))
        }
        return "typed \(text.count) characters, \(editor.string.utf16.count) in the file"
    }

    /// `editcaret <offset>`: moves the caret to that character offset, as a click there would.
    private static func editCaret(_ offset: String) -> String {
        guard let editor = codeEditor else { return "no code editor" }
        guard let offset = Int(offset) else { return "editcaret needs an offset" }
        let location = min(max(offset, 0), editor.string.utf16.count)
        editor.window?.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: location, length: 0))
        return "caret at \(location)"
    }

    private static func find(_ label: String, in element: any NSAccessibilityProtocol, depth: Int) -> (any NSAccessibilityProtocol)? {
        guard depth < 40 else { return nil }
        // A toolbar item's group carries its button's label too; only the button is pressed.
        if let own = element.accessibilityLabel(), own == label || own.hasPrefix(label + ","),
           element.accessibilityRole() == .button {
            return element
        }
        for child in element.accessibilityChildren() ?? [] {
            if let child = child as? any NSAccessibilityProtocol, let found = find(label, in: child, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    /// Every element's role, label and title, indented by depth: what `press` can find.
    private static func dump(_ element: any NSAccessibilityProtocol, depth: Int) {
        guard depth < 40 else { return }
        let role = element.accessibilityRole()?.rawValue ?? "?"
        log(String(repeating: "  ", count: depth) + "\(role) label=\(element.accessibilityLabel() ?? "") title=\(element.accessibilityTitle() ?? "")")
        for child in element.accessibilityChildren() ?? [] {
            if let child = child as? any NSAccessibilityProtocol { dump(child, depth: depth + 1) }
        }
    }

    /// The view tree, with each view's own accessibility children counted.
    private static func dumpViews(_ view: NSView, depth: Int) {
        guard depth < 40 else { return }
        let children = view.accessibilityChildren() ?? []
        let labels = children.compactMap { ($0 as? any NSAccessibilityProtocol)?.accessibilityLabel() }.prefix(6)
        let own = view is NSControl ? " control frame=\(view.convert(view.bounds, to: nil))" : ""
        log(String(repeating: "  ", count: depth) + "\(type(of: view)) ax=\(children.count)\(own) \(labels.joined(separator: " | "))")
        for subview in view.subviews { dumpViews(subview, depth: depth + 1) }
    }

    /// The window frame's views outside the content: the toolbar, its items and their labels.
    private static func dumpToolbar(_ view: NSView, depth: Int) {
        guard depth < 12, view !== settingsWindow?.contentView else { return }
        let text = (view as? NSTextField).map { " \"\($0.stringValue)\" font=\($0.font?.pointSize ?? 0) \($0.font?.fontName ?? "")" } ?? ""
        log(String(repeating: "  ", count: depth) + "\(type(of: view)) \(view.convert(view.bounds, to: nil))\(text)")
        for subview in view.subviews { dumpToolbar(subview, depth: depth + 1) }
    }

    /// `menu View`: each item of a menu bar menu with its shortcut, one level of submenus indented.
    private static func menu(_ title: String) -> String {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == title })?.submenu else { return "no \(title) menu" }
        refresh(menu)
        func list(_ menu: NSMenu, depth: Int) {
            for item in menu.items {
                guard !item.isSeparatorItem else { log(String(repeating: "  ", count: depth) + "—"); continue }
                let shortcut = item.keyEquivalent.isEmpty ? "" : " " + shortcutText(item)
                log(String(repeating: "  ", count: depth) + item.title + shortcut + (item.isEnabled ? "" : " (disabled)"))
                if depth == 0, let submenu = item.submenu { list(submenu, depth: 1) }
            }
        }
        list(menu, depth: 0)
        return "\(menu.items.count) items"
    }

    /// SwiftUI retitles its command items when the menu is about to open, as a click would.
    private static func refresh(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
    }

    private static func shortcutText(_ item: NSMenuItem) -> String {
        let flags = item.keyEquivalentModifierMask
        var text = ""
        if flags.contains(.control) { text += "⌃" }
        if flags.contains(.option) { text += "⌥" }
        if flags.contains(.shift) || item.keyEquivalent != item.keyEquivalent.lowercased() { text += "⇧" }
        if flags.contains(.command) { text += "⌘" }
        let names: [Character: String] = [
            Character(UnicodeScalar(NSUpArrowFunctionKey)!): "↑", Character(UnicodeScalar(NSDownArrowFunctionKey)!): "↓",
            Character(UnicodeScalar(NSLeftArrowFunctionKey)!): "←", Character(UnicodeScalar(NSRightArrowFunctionKey)!): "→",
            "\t": "⇥", "\r": "↩", " ": "Space",
        ]
        return text + item.keyEquivalent.map { names[$0] ?? String($0).uppercased() }.joined()
    }

    /// `tabs`: how many Settings tabs show, of how many, at what window width; none should be in
    /// the » overflow.
    private static func tabs() -> String {
        guard let window = settingsWindow, let toolbar = window.toolbar else { return "no Settings toolbar" }
        let visible = toolbar.visibleItems ?? []
        let clipped = toolbar.items.filter { item in !visible.contains { $0 === item } }.map(\.label)
        return "\(visible.count) of \(toolbar.items.count) tabs at \(Int(window.frame.width)) pt"
            + (clipped.isEmpty ? "" : ", clipped: " + clipped.joined(separator: ", "))
    }

    /// `maintabs`: the chats window's toolbar items by identifier and label, and which of them
    /// went into the » overflow.
    private static func mainToolbarItems() -> String {
        guard let window = mainWindow, let toolbar = window.toolbar else { return "no chats toolbar" }
        let visible = toolbar.visibleItems ?? []
        for item in toolbar.items {
            let shown = visible.contains { $0 === item } ? "shown" : "clipped"
            let label = item.label.isEmpty ? (item.view?.accessibilityLabel() ?? "") : item.label
            log("  \(item.itemIdentifier.rawValue) \"\(label)\" \(shown)")
        }
        return "\(visible.count) of \(toolbar.items.count) items at \(Int(window.frame.width)) pt"
    }

    /// `item View > Show Sidebar`: the item whose title starts with the words given, chosen as
    /// a click would, so its title can change with the state ("Show Sidebar", "Hide Sidebar").
    private static func item(_ path: String) -> String {
        let names = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        guard names.count == 2,
              let menu = NSApp.mainMenu?.items.first(where: { $0.title == names[0] })?.submenu
        else { return "item needs <menu> > <item>" }
        refresh(menu)
        guard let index = menu.items.firstIndex(where: { $0.title.hasPrefix(names[1]) }) else { return "no \(names[1])" }
        guard menu.items[index].isEnabled else { return "\(menu.items[index].title) is disabled" }
        let title = menu.items[index].title
        menu.performActionForItem(at: index)
        return "chose \(title)"
    }

    /// `mainkey esc`: Esc handed to the chats window, which a locked screen can't send.
    /// `mainkey cmd+r`: ⌘R routed as the app routes it, to the window's key equivalents, then the
    /// menus, which answer from the key window's focused values.
    private static func mainKey(_ combo: String) -> String {
        // Tab, the arrows and Return go to the first responder as typed keys do, so `.onKeyPress`
        // and the key view loop see them (the project home's lanes, `docs/projects.md` §2).
        if let (characters, code) = typedKeys[combo] {
            guard let window = mainWindow else { return "no chats window" }
            var flags: NSEvent.ModifierFlags = []
            if code >= 123 { flags.formUnion([.function, .numericPad]) }
            guard let event = keyEvent(characters, code: code, flags: flags, in: window) else { return "no event" }
            window.sendEvent(event)
            return "sent"
        }
        let (flags, characters, code): (NSEvent.ModifierFlags, String, UInt16)
        switch combo {
        case "esc": (flags, characters, code) = ([], "\u{1b}", 53)
        case "cmd+r": (flags, characters, code) = (.command, "r", 15)
        case "cmd+c": (flags, characters, code) = (.command, "c", 8)
        case "shift+cmd+c": (flags, characters, code) = ([.command, .shift], "c", 8)
        case "shift+cmd+r": (flags, characters, code) = ([.command, .shift], "r", 15)
        default: return "only esc, cmd+r, cmd+c, shift+cmd+c, shift+cmd+r, tab, up, down, left, right and return are supported"
        }
        // Esc goes to a sheet over the chats window when there is one, as it would typed.
        let target = combo == "esc" ? (mainWindow?.attachedSheet ?? mainWindow) : mainWindow
        guard let window = target, let event = keyEvent(characters, code: code, flags: flags, in: window) else {
            return "no chats window"
        }
        if window.performKeyEquivalent(with: event) { return "handled" }
        guard combo == "cmd+r" || combo == "cmd+c" || combo == "shift+cmd+c" || combo == "shift+cmd+r" else { return "not handled" }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) == true ? "handled by the menu" : "not handled"
    }

    private static let typedKeys: [String: (String, UInt16)] = [
        "tab": ("\t", 48), "return": ("\r", 36),
        "left": (String(UnicodeScalar(NSLeftArrowFunctionKey)!), 123), "right": (String(UnicodeScalar(NSRightArrowFunctionKey)!), 124),
        "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125), "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126),
    ]

    private static func key(_ combo: String) -> String {
        if combo == "cmd+r" { return settingsCommandR() }
        guard combo == "cmd+[" || combo == "return" else { return "only cmd+[, cmd+r and return are supported" }
        // Return goes to a sheet over Settings when there is one: its default button.
        guard let settings = settingsWindow else { return "no Settings window" }
        let window = combo == "return" ? (settings.attachedSheet ?? settings) : settings
        let (flags, characters, code): (NSEvent.ModifierFlags, String, UInt16) = combo == "return" ? ([], "\r", 36) : (.command, "[", 33)
        guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
              )
        else { return "no event" }
        return window.performKeyEquivalent(with: event) ? "handled" : "not handled"
    }

    /// ⌘R with the Settings window in front: its key equivalents, then the menus, which answer
    /// from the Settings scene's focused values (Setup's Check Again, `docs/setup.md` §3).
    private static func settingsCommandR() -> String {
        guard let settings = settingsWindow, let event = keyEvent("r", code: 15, flags: .command, in: settings) else {
            return "no Settings window"
        }
        if settings.performKeyEquivalent(with: event) { return "handled by the Settings window" }
        return NSApp.mainMenu?.performKeyEquivalent(with: event) == true ? "handled by the menu" : "not handled"
    }

    // MARK: The ⌘K palette

    /// The palette's field, found by its placeholder in any window, so it's found whether or not
    /// it's being edited.
    private static var paletteField: NSTextField? {
        let prompt = String(localized: "Search chats, projects and actions")
        func find(_ view: NSView) -> NSTextField? {
            // SwiftUI's own field may name its prompt to accessibility only.
            if let field = view as? NSTextField,
               field.placeholderString == prompt || field.placeholderAttributedString?.string == prompt
                || field.accessibilityPlaceholderValue() == prompt {
                return field
            }
            for subview in view.subviews {
                if let field = find(subview) { return field }
            }
            return nil
        }
        for window in NSApp.windows {
            if let content = window.contentView, let field = find(content) { return field }
        }
        return nil
    }

    /// The chats windows, by their window group's identifier. A copy launched in the background
    /// never shows its windows on the person's Space, where AppKit counts them as not visible.
    private static var chatsWindows: [NSWindow] {
        NSApp.windows.filter { $0.identifier?.rawValue.hasPrefix("\(HermesApp.mainWindow)-") == true && $0.windowNumber > 0 }
    }

    /// A key sent the way the app routes one: a ⌘ key to the window's key equivalents, then the
    /// menus, then as a keyDown to the first responder (the field editor) like every other key.
    private static func paletteKey(_ combo: String) -> String {
        guard let window = paletteField?.window else { return "no palette" }
        let named: [String: (String, UInt16)] = [
            "up": (String(UnicodeScalar(NSUpArrowFunctionKey)!), 126), "down": (String(UnicodeScalar(NSDownArrowFunctionKey)!), 125),
            "return": ("\r", 36), "esc": ("\u{1b}", 53), "space": (" ", 49),
        ]
        let digitCodes: [Character: UInt16] = ["1": 18, "2": 19, "3": 20, "4": 21, "5": 23, "6": 22, "7": 26, "8": 28, "9": 25]
        let command = combo.hasPrefix("cmd+")
        let name = command ? String(combo.dropFirst(4)) : combo
        guard let (characters, code) = named[name] ?? name.first.flatMap({ digit in digitCodes[digit].map { (name, $0) } }) else {
            return "unknown key"
        }
        var flags: NSEvent.ModifierFlags = command ? .command : []
        if name == "up" || name == "down" { flags.formUnion([.function, .numericPad]) }
        guard let event = keyEvent(characters, code: code, flags: flags, in: window) else { return "no event" }
        if command {
            if window.performKeyEquivalent(with: event) { return "handled by the window" }
            if NSApp.mainMenu?.performKeyEquivalent(with: event) == true { return "handled by the menu" }
        }
        window.sendEvent(event)
        return "sent"
    }

    /// One keyDown per character, so the text goes through the field editor as typing does.
    private static func paletteType(_ text: String) -> String {
        guard let window = paletteField?.window else { return "no palette" }
        for character in text {
            guard let event = keyEvent(String(character), code: character == " " ? 49 : 0, flags: [], in: window) else { return "no event" }
            window.sendEvent(event)
        }
        return "typed \(text.count) keys"
    }

    private static func keyEvent(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code
        )
    }

    /// `palette`: the field's text, whether it's being edited, its field editor's corrections, and
    /// the chats windows with their titles, which name what each one shows. The palette's rows
    /// aren't listed: SwiftUI doesn't hand them to the app's own accessibility walk.
    private static func paletteDump() -> String {
        let windows = chatsWindows.map { "\"\($0.title)\"" }
        let chats = "chats windows: \(windows.count) (\(windows.joined(separator: ", ")))"
        guard let field = paletteField, let window = field.window else {
            return "palette closed · \(chats)"
        }
        let editor = (field.currentEditor() ?? window.fieldEditor(false, for: field)) as? NSTextView
        let corrections = editor.map {
            "replacement \($0.isAutomaticTextReplacementEnabled), spelling correction \($0.isAutomaticSpellingCorrectionEnabled), "
                + "spell checking \($0.isContinuousSpellCheckingEnabled)"
        } ?? "no field editor"
        return "field \"\(field.stringValue)\" (\(field.currentEditor() == nil ? "not editing" : "editing")) · \(corrections) · \(chats)"
    }

    /// The sidebar's lists in the chats window: scroll views over tables, narrower than half the
    /// window and starting in its left half. On the Mac each mode keeps a list of its own.
    private static func sidebarScrollViews(in window: NSWindow) -> [NSScrollView] {
        var found: [NSScrollView] = []
        func visit(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTableView {
                let frame = scroll.convert(scroll.bounds, to: nil)
                if frame.width < window.frame.width / 2, frame.minX < window.frame.width / 2 { found.append(scroll) }
            }
            view.subviews.forEach(visit)
        }
        window.contentView.map(visit)
        return found
    }

    /// `sidebarlists`: per list, hidden or shown, rows, scroll position, and whether the key view
    /// loop (what Tab walks), a click at its middle, or the window's accessibility tree reaches it.
    private static func sidebarLists() -> String {
        guard let window = mainWindow else { return "no chats window" }
        let lists = sidebarScrollViews(in: window)
        guard !lists.isEmpty else { return "no sidebar list" }
        // Every view Tab can reach from the window's first view, the way AppKit walks it.
        var keyViews: [NSView] = []
        var next = window.contentView?.nextValidKeyView
        while let view = next, keyViews.count < 2000, !keyViews.contains(where: { $0 === view }) {
            keyViews.append(view)
            next = view.nextValidKeyView
        }
        var axElements: [NSObject] = []
        func walkAX(_ element: Any, depth: Int) {
            guard depth < 40, let object = element as? NSObject else { return }
            axElements.append(object)
            for child in (element as? any NSAccessibilityProtocol)?.accessibilityChildren() ?? [] {
                walkAX(child, depth: depth + 1)
            }
        }
        walkAX(window, depth: 0)
        return lists.enumerated().map { index, scroll in
            let table = scroll.documentView as? NSTableView
            let clip = scroll.contentView
            let inside = { (view: NSView) in view === scroll || view.isDescendant(of: scroll) }
            let center = scroll.convert(NSPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            // hitTest takes a point in the receiver's superview, as a click's does.
            let hit = window.contentView.flatMap { content in content.hitTest(content.superview?.convert(center, from: nil) ?? center) }
            let tabbable = keyViews.filter(inside).count
            let inAX = axElements.contains { element in (element as? NSView).map(inside) ?? false }
            let state = scroll.isHiddenOrHasHiddenAncestor ? "hidden" : "shown"
            return "list \(index) \(state) alpha \(String(format: "%.2f", scroll.alphaValue)) rows \(table?.numberOfRows ?? -1) "
                + "at \(Int(clip.bounds.minY)) of \(Int(scroll.documentView?.frame.height ?? 0)) (inset \(Int(scroll.contentInsets.top))) "
                + "keyViews \(tabbable) tableTakesKey \(table?.canBecomeKeyView ?? false) "
                + "click \(hit.map(inside) ?? false ? "lands" : "misses") ax \(inAX ? "listed" : "absent")"
        }.joined(separator: " | ")
    }

    /// `sidebarat 600`: the shown sidebar list scrolled to 600 points from its top.
    private static func sidebarAt(_ argument: String) -> String {
        guard let window = mainWindow else { return "no chats window" }
        guard let top = Double(argument) else { return "sidebarat needs points" }
        guard let scroll = sidebarScrollViews(in: window).first(where: { !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0 }) else {
            return "no shown sidebar list"
        }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: top))
        scroll.reflectScrolledClipView(clip)
        return "at \(Int(clip.bounds.minY))"
    }

    private static let frames = Logger(subsystem: "co.caffeinatedcode.hermes", category: "frames")

    private static func log(_ line: String) {
        print("HERMES_MAC_DRIVE \(line)")
        fflush(stdout)
        // In the frames log too, timed, so a step can be matched with what the app did after it.
        frames.debug("HERMES_MAC_DRIVE \(line, privacy: .public)")
        guard let path = UserDefaults.standard.string(forKey: "HERMES_MAC_DRIVE_LOG"),
              let data = "HERMES_MAC_DRIVE \(line)\n".data(using: .utf8)
        else { return }
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            FileManager.default.createFile(atPath: path, contents: data)
        }
    }
}

/// The app's look for a check: an appearance (nil follows the Mac), with or without the palette's
/// Increase Contrast colors (`DebugIncreaseContrast`). Views that read `colorSchemeContrast`, and
/// the system's own controls, still follow the Mac's setting: that key is read-only.
@MainActor
enum MacDebugLook {
    /// Returns once the windows show the look. A window keeps the colors it resolved until its
    /// appearance changes, and light to light+contrast changes none, so when the contrast changes
    /// the app shows the opposite appearance for a moment first. It has to arrive before the next
    /// one is set: AppKit hands windows the app's appearance about 0.25 s later, and a change there
    /// and back within that time is no change. Changing each window's own appearance instead is
    /// quicker, but leaves some of its views in the opposite one.
    static func apply(_ name: NSAppearance.Name?, increasesContrast: Bool) async {
        if DebugIncreaseContrast.isOn != increasesContrast {
            DebugIncreaseContrast.isOn = increasesContrast
            NSApp.appearance = NSAppearance(named: isDark(NSApp.effectiveAppearance) ? .aqua : .darkAqua)
            await windowsFollow()
        }
        NSApp.appearance = name.flatMap(NSAppearance.init(named:))
        await windowsFollow()
    }

    /// Waits, for a second at most, until the windows have the app's appearance, then for them to
    /// draw in it. A window with an appearance of its own never takes the app's.
    private static func windowsFollow() async {
        let app = isDark(NSApp.effectiveAppearance)
        for _ in 0..<50 {
            let waiting = NSApp.windows.contains {
                $0.isVisible && $0.appearance == nil && isDark($0.effectiveAppearance) != app
            }
            guard waiting else { break }
            try? await Task.sleep(for: .milliseconds(20))
        }
        try? await Task.sleep(for: .milliseconds(100))
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}
#endif
