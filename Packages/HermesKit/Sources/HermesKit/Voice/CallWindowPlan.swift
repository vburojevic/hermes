import Foundation

/// Where a call shows on the Mac (`docs/voice.md` §4.5): its own window, the pill at the top of a
/// chats window when it's minimised, or the window's Dock tile. A call, or one waiting to start,
/// always shows in one of them, so the microphone is never live behind nothing.
///
/// The app tells it what happened (the call started or ended, the window closed, a chats window
/// went away) and does what it answers. It keeps its own idea of the window, set as soon as it
/// asks for a change, so asking twice never opens or closes it twice.
public struct CallWindowPlan: Equatable, Sendable {
    public enum Window: Equatable, Sendable {
        case closed
        case onScreen
        /// In the Dock: the call shows there, and comes back when the person clicks it.
        case miniaturized
    }

    public enum Event: Equatable, Sendable {
        /// A call started or ended, or one from outside the app began or stopped waiting.
        case callChanged(Bool)
        /// `TalkCenter.isExpanded` changed: a setup note and a fix minimise the call.
        case expandedChanged(Bool)
        /// The call and `TalkCenter.isExpanded` as they stand now, both at once: ending a
        /// minimised call also expands it for next time, which must never bring its window back.
        case centerChanged(hasCall: Bool, isExpanded: Bool)
        /// The pill, Show Call, the waveform on the call's chat or ⌥⌘V asked for the call.
        case showRequested
        case windowOpened
        /// The person closed the window (its close button, ⌘W), or the app did.
        case windowClosed(byPerson: Bool)
        case windowMiniaturized
        case windowDeminiaturized
        /// Whether a chats window that shows the pill is on screen.
        case pillHostChanged(Bool)
        /// The chats window asked for didn't come in time.
        case mainWindowWaitEnded
        /// The app was hidden (⌘H) or came back.
        case appHiddenChanged(Bool)
    }

    public enum Effect: Equatable, Sendable {
        /// Opens the call's window, or brings it back from the Dock, and puts it in front.
        case showWindow
        case closeWindow
        /// Sets `TalkCenter.isExpanded`.
        case expand
        case collapse
        /// Brings a chats window to the front, opening one if none is left, for the pill.
        case showMainWindow
    }

    public private(set) var hasCall: Bool
    public private(set) var isExpanded: Bool
    public private(set) var window: Window
    public private(set) var pillHostOnScreen: Bool
    public private(set) var appHidden: Bool
    /// A chats window was asked for so the minimised call has somewhere to show its pill.
    public private(set) var waitsForMainWindow = false

    public init(
        hasCall: Bool = false, isExpanded: Bool = true, window: Window = .closed,
        pillHostOnScreen: Bool = false, appHidden: Bool = false
    ) {
        self.hasCall = hasCall
        self.isExpanded = isExpanded
        self.window = window
        self.pillHostOnScreen = pillHostOnScreen
        self.appHidden = appHidden
    }

    /// The call's window is up and showing it. ⌥⌘V ends the call only then; otherwise it shows it.
    public var showsCallWindow: Bool { hasCall && isExpanded && window == .onScreen }

    /// What to do from where things stand, with nothing new: when the app starts watching, or a
    /// window comes back.
    public mutating func settle() -> [Effect] {
        reconcile(minimised: false)
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        // Minimised just now, by the person or the app: the pill needs a chats window to show in.
        var minimised = false
        switch event {
        case .callChanged(let has):
            guard has != hasCall else { return [] }
            hasCall = has
            waitsForMainWindow = false
        case .expandedChanged(let expanded):
            // The answer to this plan's own expand or collapse, or nothing new.
            guard expanded != isExpanded else { return [] }
            isExpanded = expanded
            minimised = !expanded
            if expanded { waitsForMainWindow = false }
        case .centerChanged(let has, let expanded):
            guard has != hasCall || expanded != isExpanded else { return [] }
            let wasExpanded = isExpanded
            if has != hasCall {
                hasCall = has
                waitsForMainWindow = false
            }
            isExpanded = expanded
            if expanded { waitsForMainWindow = false }
            minimised = has && wasExpanded && !expanded
        case .showRequested:
            guard hasCall else { return [] }
            if !isExpanded {
                isExpanded = true
                effects.append(.expand)
            }
            // Always, even when the window is thought to be up: it can be behind other windows.
            window = .onScreen
            waitsForMainWindow = false
            return effects + [.showWindow]
        case .windowOpened:
            // Not asked for here: the person opened it (the Window menu), so it shows the call.
            let fromPerson = window != .onScreen
            window = .onScreen
            if fromPerson, hasCall, !isExpanded {
                isExpanded = true
                waitsForMainWindow = false
                effects.append(.expand)
            }
        case .windowClosed(let byPerson):
            guard window != .closed || byPerson else { return [] }
            window = .closed
            if byPerson, hasCall, isExpanded {
                isExpanded = false
                minimised = true
                effects.append(.collapse)
            }
        case .windowMiniaturized:
            window = .miniaturized
            if hasCall, isExpanded {
                isExpanded = false
                effects.append(.collapse)
            }
        case .windowDeminiaturized:
            window = .onScreen
            if hasCall, !isExpanded {
                isExpanded = true
                waitsForMainWindow = false
                effects.append(.expand)
            }
        case .pillHostChanged(let onScreen):
            guard onScreen != pillHostOnScreen else { return [] }
            pillHostOnScreen = onScreen
            if onScreen { waitsForMainWindow = false }
        case .mainWindowWaitEnded:
            guard waitsForMainWindow else { return [] }
            waitsForMainWindow = false
        case .appHiddenChanged(let hidden):
            guard hidden != appHidden else { return [] }
            appHidden = hidden
        }
        return effects + reconcile(minimised: minimised)
    }

    private mutating func reconcile(minimised: Bool) -> [Effect] {
        guard hasCall else {
            waitsForMainWindow = false
            guard window != .closed else { return [] }
            window = .closed
            return [.closeWindow]
        }
        // Hidden with ⌘H: opening a window would bring the app back. It settles once it's back.
        guard !appHidden else { return [] }
        if isExpanded {
            guard window != .onScreen else { return [] }
            window = .onScreen
            return [.showWindow]
        }
        var effects: [Effect] = []
        if window == .onScreen {
            window = .closed
            effects.append(.closeWindow)
        }
        // The Dock tile shows the call, and so does the pill where a chats window is up.
        guard window == .closed, !pillHostOnScreen, !waitsForMainWindow else { return effects }
        if minimised {
            // Minimised with no chats window up: one comes forward with the pill.
            waitsForMainWindow = true
            effects.append(.showMainWindow)
        } else {
            // The last chats window closed, or none came: the call goes back to its window.
            isExpanded = true
            window = .onScreen
            effects += [.expand, .showWindow]
        }
        return effects
    }
}
