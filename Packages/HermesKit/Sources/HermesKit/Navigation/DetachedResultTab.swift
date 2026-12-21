import Foundation

// Mac keyboard-first focus and result tabs in their own windows (`docs/inspector.md` §1): the
// result commands Quick Open and a focused result's context menu offer, where each one acts, the
// breadcrumb a detached tab window shows, what happens when its chat window closes, and where
// keyboard focus goes back to. Every command acts on the window in front; the one way out of it is
// a detached tab going back to the chat window it came from. The Talk panel never takes focus.

// MARK: - Shortcuts

/// A key and its modifiers, as a menu shows them (`⇧⌘O`).
public struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public enum Key: Hashable, Sendable {
        /// A printing key, lowercase (`"o"`, `"["`, `"1"`).
        case character(Character)
        case escape
        case tab
        case upArrow
        case downArrow
        case leftArrow
        case rightArrow
    }

    public var key: Key
    public var modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// `⌘` plus a printing key.
    public static func command(_ character: Character, _ extra: Modifiers = []) -> KeyCombo {
        KeyCombo(.character(character), extra.union(.command))
    }

    /// Modifiers in the order macOS menus print them (⌃⌥⇧⌘), then the key.
    public var description: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case .character(let character): text += String(character).uppercased()
        case .escape: text += "⎋"
        case .tab: text += "⇥"
        case .upArrow: text += "↑"
        case .downArrow: text += "↓"
        case .leftArrow: text += "←"
        case .rightArrow: text += "→"
        }
        return text
    }
}

/// Every keyboard shortcut Hermes's Mac menus hold, one entry each, so a new one can be checked
/// against the rest. Close Tab (⌘W) is the one that shares its keys with a system item: it takes
/// ⌘W only while the Inspector or a detached result tab has focus, and the window closes otherwise
/// (`docs/inspector.md` §1).
public enum MacMenuShortcut: Hashable, Sendable {
    // File
    case newItem, newBot, newWindow, openQuickly
    // View
    case chats, bots, tasks, skills, board, moveCardRight, moveCardLeft, toggleSidebar
    // Chat
    case stop, routines, reload, team, talk, inspector, openAddress, terminal
    /// Inspector Tabs, 1 to 9.
    case inspectorTab(Int)
    case findInChat, searchChats, undoFileChanges, replyToSelection
    case jumpToLatest, nextUnread, previousUnread, markUnread, nextConversation, previousConversation
    /// A gateway, 1 to 9.
    case gateway(Int)
    // Results (Wave 4C)
    case result(ResultCommand)

    /// Every entry, in menu order.
    public static var all: [MacMenuShortcut] {
        var all: [MacMenuShortcut] = [
            .newItem, .newBot, .newWindow, .openQuickly,
            .chats, .bots, .tasks, .skills, .board, .moveCardRight, .moveCardLeft, .toggleSidebar,
            .stop, .routines, .reload, .team, .talk, .inspector, .openAddress, .terminal,
        ]
        all += (1...9).map(MacMenuShortcut.inspectorTab)
        all += [
            .findInChat, .searchChats, .undoFileChanges, .replyToSelection,
            .jumpToLatest, .nextUnread, .previousUnread, .markUnread, .nextConversation, .previousConversation,
        ]
        all += (1...9).map(MacMenuShortcut.gateway)
        // Quick Open is `.openQuickly` above, and Esc belongs to whatever has focus, not a menu.
        all += ResultCommand.allCases.filter { $0 != .quickOpen && $0 != .escape }.map(MacMenuShortcut.result)
        return all
    }

    public var combo: KeyCombo {
        switch self {
        case .newItem: .command("n")
        case .newBot: .command("n", .shift)
        case .newWindow: .command("n", .option)
        case .openQuickly: .command("k")
        case .chats: .command("1")
        case .bots: .command("2")
        case .tasks: .command("1", .shift)
        case .skills: .command("2", .shift)
        case .board: .command("b", .shift)
        case .moveCardRight: KeyCombo(.rightArrow, .command)
        case .moveCardLeft: KeyCombo(.leftArrow, .command)
        case .toggleSidebar: .command("s", .control)
        case .stop: .command(".")
        case .routines: .command("r", .option)
        case .reload: .command("r")
        case .team: .command("t", .option)
        case .talk: .command("v", .option)
        case .inspector: .command("i", .option)
        case .openAddress: .command("l")
        case .terminal: .command("p", .option)
        case .inspectorTab(let index): .command(Self.digit(index), .option)
        case .findInChat: .command("f")
        case .searchChats: .command("f", .option)
        case .undoFileChanges: .command("z", .option)
        case .replyToSelection: .command("r", .shift)
        case .jumpToLatest: KeyCombo(.downArrow, .command)
        case .nextUnread: KeyCombo(.downArrow, [.command, .option])
        case .previousUnread: KeyCombo(.upArrow, [.command, .option])
        case .markUnread: .command("u", .shift)
        case .nextConversation: KeyCombo(.tab, .control)
        case .previousConversation: KeyCombo(.tab, [.control, .shift])
        case .gateway(let index): .command(Self.digit(index), .control)
        case .result(let command): command.combo
        }
    }

    private static func digit(_ index: Int) -> Character {
        Character(String(min(max(index, 1), 9)))
    }

    /// Keys macOS keeps for itself in every app. None of Hermes's own may take them. (⌘W, Close,
    /// is left out: Close Tab shares it on purpose, see above.)
    public static let systemReserved: Set<KeyCombo> = [
        .command("q"), .command("h"), .command("h", .option), .command("m"),
        .command("c"), .command("v"), .command("x"), .command("a"), .command("z"), .command("z", .shift),
        .command(","), .command("f", .control), .command("`"), .command("/", .shift),
    ]
}

// MARK: - Results

/// What a result command does, wherever it's offered: Quick Open's results palette (⌘K), a
/// focused result's context menu, the Chat menu and the keyboard.
public enum ResultCommand: String, CaseIterable, Hashable, Sendable {
    /// ⌘K: show or hide this window's Quick Open.
    case quickOpen
    /// ⇧⌘O: the focused result in this window's Inspector, with focus in it.
    case openResult
    /// ⌘[: back to the turn the result came from.
    case returnToSource
    /// ⌥⌘W: the focused result in its own window.
    case detachResultTab
    /// ⌥⌘C: the result's file path on the gateway, to the clipboard.
    case copyGatewayPath
    /// ⌘W: close the result's tab and give focus back to the composer.
    case closeTab
    /// Esc: close Quick Open, or dock a detached tab back and give focus back to its composer.
    case escape

    public var combo: KeyCombo {
        switch self {
        case .quickOpen: .command("k")
        case .openResult: .command("o", .shift)
        case .returnToSource: .command("[")
        case .detachResultTab: .command("w", .option)
        case .copyGatewayPath: .command("c", .option)
        case .closeTab: .command("w")
        case .escape: KeyCombo(.escape)
        }
    }

    /// The name in Quick Open's results palette and the Chat menu.
    public var title: String {
        switch self {
        case .quickOpen: String(localized: "Open Quickly…")
        case .openResult: String(localized: "Open Result")
        case .returnToSource: String(localized: "Return to Source")
        case .detachResultTab: String(localized: "Detach Result Tab to New Window")
        case .copyGatewayPath: String(localized: "Copy Gateway Path")
        case .closeTab: String(localized: "Close Tab")
        case .escape: String(localized: "Close")
        }
    }

    /// The name in a focused result's context menu (`macFocusedResultWithContextMenu`), where
    /// detaching reads as the strip's Open in New Window and closing says where focus goes.
    public var contextMenuTitle: String {
        switch self {
        case .detachResultTab: String(localized: "Open in New Window")
        case .closeTab: String(localized: "Close Tab & Restore Focus")
        default: title
        }
    }
}

/// The chat turn a result came from, and the window that chat was in.
public struct ResultSource: Hashable, Codable, Sendable {
    /// The chat window the result came from.
    public var windowID: UUID
    public var workspaceID: UUID
    public var conversationID: UUID
    /// The chat's title as the sidebar shows it.
    public var chatTitle: String
    /// The turn, counted from 1, or nil when the result isn't tied to one (an address the person
    /// opened).
    public var turn: Int?

    public init(windowID: UUID, workspaceID: UUID, conversationID: UUID, chatTitle: String, turn: Int?) {
        self.windowID = windowID
        self.workspaceID = workspaceID
        self.conversationID = conversationID
        self.chatTitle = chatTitle
        self.turn = turn
    }

    /// `From: Disk cleanup · Turn 4`, with `· Window 1` when more than one chat window is open.
    public func breadcrumb(windowNumber: Int? = nil) -> String {
        let title = chatTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var parts = [title.isEmpty ? String(localized: "New Chat") : title]
        if let turn { parts.append(String(localized: "Turn \(turn)")) }
        if let windowNumber { parts.append(String(localized: "Window \(windowNumber)")) }
        return String(localized: "From: \(parts.joined(separator: " · "))")
    }

    /// The stale banner's action (`macStaleSourceBanner`).
    public var reopenTitle: String {
        if let turn { return String(localized: "Reopen Turn \(turn)") }
        return String(localized: "Reopen Chat")
    }

    /// The detached window a tab of this chat opens in.
    public func detachedKey(tabID: String) -> DetachedTabKey {
        DetachedTabKey(workspaceID: workspaceID, conversationID: conversationID, tabID: tabID)
    }
}

/// A detached tab's window, named as the app's `InspectorWindowRef` names it: tab ids are unique
/// only within a chat (every chat has a `turnChanges:turn` tab), so the chat is part of the key.
public struct DetachedTabKey: Hashable, Codable, Sendable {
    public var workspaceID: UUID
    public var conversationID: UUID
    public var tabID: String

    public init(workspaceID: UUID, conversationID: UUID, tabID: String) {
        self.workspaceID = workspaceID
        self.conversationID = conversationID
        self.tabID = tabID
    }
}

/// The result with keyboard focus in the window in front: a tab in a chat window's Inspector, or
/// the tab a detached window shows.
public struct FocusedResult: Hashable, Sendable {
    public var tabID: String
    /// The window it has focus in.
    public var window: ResultWindow
    public var source: ResultSource
    /// Its file on the gateway, when it is one.
    public var gatewayPath: String?

    public init(tabID: String, window: ResultWindow, source: ResultSource, gatewayPath: String? = nil) {
        self.tabID = tabID
        self.window = window
        self.source = source
        self.gatewayPath = gatewayPath
    }
}

/// A Mac window, as far as keyboard focus goes.
public enum ResultWindow: Hashable, Sendable {
    /// A chat window (the main window group), by its window id.
    case chat(UUID)
    /// A result tab in its own window (`InspectorTabWindow`).
    case detachedTab(DetachedTabKey)
    /// The floating Talk call panel, which never takes keyboard focus.
    case talkPanel
    /// Settings, Version History and any other window without results.
    case other
}

/// Where keyboard focus goes inside a chat window.
public enum FocusTarget: Hashable, Sendable {
    case composer
    /// A turn of the chat, counted from 1.
    case turn(Int)
    /// A result tab in the window's Inspector.
    case result(String)
}

/// Keyboard focus moving to a chat window, which comes to the front.
public struct FocusTransfer: Hashable, Sendable {
    public var window: UUID
    public var target: FocusTarget
    /// False under Reduce Motion and Low Power Mode: First Responder moves at once (0 ms), with no
    /// scroll flight to the turn.
    public var animated: Bool

    public init(window: UUID, target: FocusTarget, animated: Bool) {
        self.window = window
        self.target = target
        self.animated = animated
    }
}

/// What the person asked motion to do.
public struct MotionPreference: Hashable, Sendable {
    public var reduceMotion: Bool
    public var lowPowerMode: Bool

    public init(reduceMotion: Bool = false, lowPowerMode: Bool = false) {
        self.reduceMotion = reduceMotion
        self.lowPowerMode = lowPowerMode
    }

    public static let standard = MotionPreference()

    /// Focus moves animate only when neither is on.
    public var animatesFocus: Bool { !reduceMotion && !lowPowerMode }
}

/// What a result command does once routed. Everything names the window it touches.
public enum ResultAction: Hashable, Sendable {
    /// The command does nothing here; its menu item is off.
    case unavailable
    /// The command isn't the results' to answer: the system's (⌘W closes the window) or the
    /// focused view's (Esc) runs.
    case passThrough
    case toggleQuickOpen(window: UUID)
    case closeQuickOpen(window: UUID)
    case openResult(tabID: String, window: UUID)
    case focus(FocusTransfer)
    /// Opens the result in its own window, recording where it came from.
    case detach(tabID: String, source: ResultSource)
    case copyGatewayPath(String)
    /// Closes the tab in this chat window's Inspector, then moves focus.
    case closeInspectorTab(tabID: String, window: UUID, then: FocusTransfer)
    /// Closes a detached tab's window, docking the tab back in its chat's Inspector, then moves
    /// focus to the chat window it came from (none when that window was closed).
    case redock(DetachedTabKey, then: FocusTransfer?)
    /// The source chat window was closed: open a chat window on that chat at that turn.
    case reopen(DetachedTabKey, source: ResultSource)

    /// Every chat window the action touches or focuses.
    public var windows: Set<UUID> {
        switch self {
        case .unavailable, .passThrough, .copyGatewayPath, .reopen: []
        case .toggleQuickOpen(let window), .closeQuickOpen(let window), .openResult(_, let window): [window]
        case .focus(let transfer): [transfer.window]
        case .detach(_, let source): [source.windowID]
        case .closeInspectorTab(_, let window, let then): [window, then.window]
        case .redock(_, let then): then.map { [$0.window] } ?? []
        }
    }

    public var isAvailable: Bool { self != .unavailable }
}

/// A result tab in its own window and where it came from.
public struct DetachedResultTab: Hashable, Sendable {
    public var tabID: String
    public var source: ResultSource
    /// The chat window it came from was closed (`macStaleSourceBanner`).
    public var isStale: Bool

    public init(tabID: String, source: ResultSource, isStale: Bool = false) {
        self.tabID = tabID
        self.source = source
        self.isStale = isStale
    }

    public var key: DetachedTabKey { source.detachedKey(tabID: tabID) }

    /// The `caution` banner's line while stale.
    public static var staleMessage: String { String(localized: "Source chat window was closed") }
}

/// One entry in Quick Open's results palette or a focused result's context menu.
public struct ResultMenuItem: Hashable, Sendable, Identifiable {
    public var command: ResultCommand
    public var title: String
    public var combo: KeyCombo
    public var isEnabled: Bool

    public var id: ResultCommand { command }
}

// MARK: - Windows

/// The Mac's chat windows, detached result tabs and the window in front, and the routing of every
/// result command against them. Pure state: the app reports windows opening, closing and coming
/// to the front, and carries out the `ResultAction` a command returns.
public struct ResultWindows: Hashable, Sendable {
    /// Open chat windows and the number each one shows in a breadcrumb (`Window 1`): the lowest
    /// free number when it opened, kept while it stays open.
    public private(set) var chatWindows: [UUID: Int] = [:]
    /// Detached result tabs, by the window they're in.
    public private(set) var detached: [DetachedTabKey: DetachedResultTab] = [:]
    /// The window with keyboard focus. Never the Talk panel.
    public private(set) var keyWindow: ResultWindow?

    public init() {}

    // MARK: Window events

    /// A chat window opened; returns its number.
    @discardableResult
    public mutating func chatWindowOpened(_ id: UUID) -> Int {
        if let number = chatWindows[id] { return number }
        let used = Set(chatWindows.values)
        let number = (1...).first { !used.contains($0) } ?? 1
        chatWindows[id] = number
        return number
    }

    /// A chat window closed: the tabs detached from it stay open, marked stale.
    public mutating func chatWindowClosed(_ id: UUID) {
        chatWindows[id] = nil
        for (key, tab) in detached where tab.source.windowID == id {
            detached[key]?.isStale = true
        }
        if keyWindow == .chat(id) { keyWindow = nil }
    }

    /// A window came to the front. The Talk panel is non-activating, so it never becomes the key
    /// window: a click on it leaves keyboard focus where it was (`macCallPanelFocusGuard`).
    public mutating func becameKey(_ window: ResultWindow) {
        guard TalkPanelFocusGuard.mayBecomeKey(window) else { return }
        if case .chat(let id) = window, chatWindows[id] == nil { chatWindowOpened(id) }
        if case .detachedTab(let key) = window, detached[key] == nil { return }
        keyWindow = window
    }

    /// A detached tab's window opened, however it got there: ⌥⌘W, a drag out of the tab strip, the
    /// strip's Open in New Window, or window restoration at launch. A tab whose chat window isn't
    /// open is stale from the start. A window that was already open keeps what it knew.
    @discardableResult
    public mutating func detachedWindowOpened(tabID: String, source: ResultSource) -> DetachedTabKey {
        let key = source.detachedKey(tabID: tabID)
        if detached[key] == nil {
            detached[key] = DetachedResultTab(tabID: tabID, source: source, isStale: chatWindows[source.windowID] == nil)
        }
        return key
    }

    /// A detached tab's window closed by any means (its close button included).
    public mutating func detachedWindowClosed(_ key: DetachedTabKey) {
        detached[key] = nil
        if keyWindow == .detachedTab(key) { keyWindow = nil }
    }

    /// Reopen Turn N opened a chat window on the source chat: the detached tab now comes from it.
    public mutating func sourceReopened(_ key: DetachedTabKey, in windowID: UUID) {
        chatWindowOpened(windowID)
        guard detached[key] != nil else { return }
        detached[key]?.source.windowID = windowID
        detached[key]?.isStale = false
    }

    // MARK: Reading

    public func detachedTab(_ key: DetachedTabKey) -> DetachedResultTab? { detached[key] }

    /// The breadcrumb a detached tab's window shows. It names the window only while more than one
    /// chat window is open, and never a window that was closed.
    public func breadcrumb(for key: DetachedTabKey) -> String? {
        guard let tab = detached[key] else { return nil }
        let number = !tab.isStale && chatWindows.count > 1 ? chatWindows[tab.source.windowID] : nil
        return tab.source.breadcrumb(windowNumber: number)
    }

    // MARK: Routing

    /// What a command does in the window in front, without changing anything.
    ///
    /// - Parameters:
    ///   - focused: the result with focus in the key window, if any. One reported for any other
    ///     window is ignored, so a stale focused value can't act on a second window.
    ///   - quickOpenShowing: the key window's Quick Open is up.
    ///   - inspectorFocused: the key chat window's Inspector panel has focus.
    public func route(
        _ command: ResultCommand,
        focused: FocusedResult? = nil,
        quickOpenShowing: Bool = false,
        inspectorFocused: Bool = false,
        motion: MotionPreference = .standard
    ) -> ResultAction {
        let focused = focused.flatMap { $0.window == keyWindow ? $0 : nil }
        switch keyWindow {
        case .chat(let window):
            return routeInChat(command, window: window, focused: focused, quickOpenShowing: quickOpenShowing,
                               inspectorFocused: inspectorFocused, motion: motion)
        case .detachedTab(let key):
            guard let tab = detached[key] else { return .unavailable }
            return routeInDetached(command, tab: tab, focused: focused, motion: motion)
        case .talkPanel, .other, nil:
            return command == .closeTab || command == .escape ? .passThrough : .unavailable
        }
    }

    private func routeInChat(
        _ command: ResultCommand, window: UUID, focused: FocusedResult?, quickOpenShowing: Bool,
        inspectorFocused: Bool, motion: MotionPreference
    ) -> ResultAction {
        // A result seen from this window always came from it; one claiming another is ignored.
        let focused = focused.flatMap { $0.source.windowID == window ? $0 : nil }
        switch command {
        case .quickOpen:
            return .toggleQuickOpen(window: window)
        case .escape:
            // Quick Open first, then the Inspector: Esc gives focus back to this window's composer
            // at once. Anywhere else it's the focused view's (a sheet's Cancel, a field's own Esc).
            if quickOpenShowing { return .closeQuickOpen(window: window) }
            guard inspectorFocused else { return .passThrough }
            return .focus(FocusTransfer(window: window, target: .composer, animated: false))
        case .openResult:
            guard let focused else { return .unavailable }
            return .openResult(tabID: focused.tabID, window: window)
        case .returnToSource:
            guard let focused, let turn = focused.source.turn else { return .unavailable }
            return .focus(FocusTransfer(window: window, target: .turn(turn), animated: motion.animatesFocus))
        case .detachResultTab:
            guard let focused, detached[focused.source.detachedKey(tabID: focused.tabID)] == nil else { return .unavailable }
            return .detach(tabID: focused.tabID, source: focused.source)
        case .copyGatewayPath:
            guard let path = focused?.gatewayPath, !path.isEmpty else { return .unavailable }
            return .copyGatewayPath(path)
        case .closeTab:
            // ⌘W closes a tab only while the Inspector has focus; otherwise it closes the window.
            guard inspectorFocused, let focused else { return .passThrough }
            return .closeInspectorTab(
                tabID: focused.tabID, window: window,
                then: FocusTransfer(window: window, target: .composer, animated: false)
            )
        }
    }

    private func routeInDetached(
        _ command: ResultCommand, tab: DetachedResultTab, focused: FocusedResult?, motion: MotionPreference
    ) -> ResultAction {
        let source = tab.source
        let sourceWindow = tab.isStale ? nil : source.windowID
        switch command {
        case .quickOpen, .openResult, .detachResultTab:
            // No Quick Open here, and the result is already open in its own window.
            return .unavailable
        case .returnToSource:
            guard let sourceWindow else { return .reopen(tab.key, source: source) }
            let target: FocusTarget = source.turn.map(FocusTarget.turn) ?? .composer
            return .focus(FocusTransfer(window: sourceWindow, target: target, animated: motion.animatesFocus))
        case .copyGatewayPath:
            // `focused` is already this window's, so it's this tab.
            guard let path = focused?.gatewayPath, !path.isEmpty else { return .unavailable }
            return .copyGatewayPath(path)
        case .closeTab, .escape:
            // Docking back is the same for both keys; focus goes to the composer the result came
            // from, at once (a first responder change has nothing to animate).
            let then = sourceWindow.map { FocusTransfer(window: $0, target: .composer, animated: false) }
            return .redock(tab.key, then: then)
        }
    }

    /// Routes a command and records what it changes here: a detach adds the tab, a redock removes
    /// it. Windows the app opens or focuses report back through the window events.
    @discardableResult
    public mutating func perform(
        _ command: ResultCommand,
        focused: FocusedResult? = nil,
        quickOpenShowing: Bool = false,
        inspectorFocused: Bool = false,
        motion: MotionPreference = .standard
    ) -> ResultAction {
        let action = route(command, focused: focused, quickOpenShowing: quickOpenShowing,
                           inspectorFocused: inspectorFocused, motion: motion)
        switch action {
        case .detach(let tabID, let source):
            detachedWindowOpened(tabID: tabID, source: source)
        case .redock(let key, let then):
            detachedWindowClosed(key)
            if let then { keyWindow = .chat(then.window) }
        case .focus(let transfer):
            keyWindow = .chat(transfer.window)
        default:
            break
        }
        return action
    }

    // MARK: Menus

    /// Quick Open's results palette (`macQuickOpenResultsPalette`): Open Result, Return to Source
    /// and Detach Result Tab to New Window, each on only where it would act.
    public func paletteItems(focused: FocusedResult?, motion: MotionPreference = .standard) -> [ResultMenuItem] {
        [ResultCommand.openResult, .returnToSource, .detachResultTab].map { command in
            ResultMenuItem(command: command, title: command.title, combo: command.combo,
                           isEnabled: route(command, focused: focused, quickOpenShowing: true, motion: motion).isAvailable)
        }
    }

    /// A focused result's context menu (`macFocusedResultWithContextMenu`): Return to Source, Open
    /// in New Window, Copy Gateway Path, Close Tab & Restore Focus.
    public func contextMenuItems(focused: FocusedResult?, motion: MotionPreference = .standard) -> [ResultMenuItem] {
        [ResultCommand.returnToSource, .detachResultTab, .copyGatewayPath, .closeTab].map { command in
            let action = route(command, focused: focused, inspectorFocused: true, motion: motion)
            let enabled: Bool
            switch command {
            case .closeTab:
                if case .closeInspectorTab = action { enabled = true }
                else if case .redock = action { enabled = true }
                else { enabled = false }
            default:
                enabled = action.isAvailable
            }
            return ResultMenuItem(command: command, title: command.contextMenuTitle, combo: command.combo, isEnabled: enabled)
        }
    }
}

// MARK: - Turns

/// The turn a result came from, as its breadcrumb names it (`Turn 4`): the replies in a chat
/// counted from 1, in the order the transcript shows them.
public enum ResultTurns {
    /// The number of the reply whose changes are `key` (`AssistantTurn.changesKey`).
    public static func number(ofChanges key: String, in rows: [TranscriptItem]) -> Int? {
        var number = 0
        for row in rows {
            guard case .assistant(let turn) = row else { continue }
            number += 1
            if turn.changesKey == key || turn.id == key { return number }
        }
        return nil
    }

    /// The transcript row of reply `number`, for scrolling to it.
    public static func rowID(ofTurn number: Int, in rows: [TranscriptItem]) -> String? {
        guard number > 0 else { return nil }
        var count = 0
        for row in rows {
            guard case .assistant(let turn) = row else { continue }
            count += 1
            if count == number { return turn.id }
        }
        return nil
    }
}

// MARK: - Talk panel

/// The floating Mac Talk call panel (`macCallPanelFocusGuard`, `docs/voice.md` §4.5) is
/// non-activating: it floats over every app, takes clicks on its buttons, and never becomes the key
/// or main window, so typing keeps going to the composer it was going to.
public enum TalkPanelFocusGuard {
    /// The panel never becomes the key window.
    public static let becomesKey = false
    /// The panel never becomes the main window.
    public static let becomesMain = false
    /// Showing the panel, or clicking it, doesn't bring Hermes in front of the app in use.
    public static let activatesApp = false

    /// Whether a window may take keyboard focus.
    public static func mayBecomeKey(_ window: ResultWindow) -> Bool {
        window != .talkPanel || becomesKey
    }

    /// The key window after the panel appears, updates or is clicked: the one before.
    public static func keyWindow(afterPanelEventWith current: ResultWindow?) -> ResultWindow? {
        current
    }
}
