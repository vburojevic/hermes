import Foundation

/// What a Mac window shows at its width (`docs/chat.md` §4): whether the sidebar sits beside the
/// chat or steps aside, and whether the Inspector opens beside the chat or over it.
///
/// Below 700 pt the sidebar collapses on its own and its button brings it back over the chat.
/// Past 700 pt it returns, unless the person hid it: a choice the person made is never undone by
/// a resize. Below 840 pt the Inspector opens over the chat rather than beside it.
public struct WindowLayout: Equatable, Sendable {
    /// Narrower than this, the sidebar steps aside.
    public static let sidebarCutoff = 700.0
    /// Narrower than this, the Inspector opens over the chat.
    public static let inspectorCutoff = 840.0
    /// Narrower than this, the Inspector beside the chat collapses the sidebar
    /// (`docs/inspector.md` §1).
    public static let inspectorHidesSidebarBelow = 1400.0

    /// The window's width; 0 until it's measured.
    public private(set) var width = 0.0
    /// The person hid the sidebar (its button or View > Hide Sidebar) while it was beside the chat.
    public private(set) var personHidSidebar = false
    /// The Inspector beside the chat collapsed the sidebar; closing it brings the sidebar back.
    public private(set) var inspectorHidSidebar = false
    /// A narrow window shows the sidebar over the chat.
    public private(set) var showsSidebarOver = false
    /// The Inspector is open, beside the chat or over it.
    public private(set) var inspectorIsOpen = false

    public init() {}

    /// Where an iPhone or iPad split view's sidebar rests when nothing else hides it
    /// (`docs/design-to-swiftui.md` §6): put away when the window is taller than wide (an iPad,
    /// or the iPhone Duo's inner display, in portrait) or under 700 pt wide, so the detail runs
    /// full width and the system's sidebar button brings it back; beside the detail otherwise.
    /// Decided by the window's size alone, never by the device or its orientation.
    public static func restsSidebarHidden(width: Double, height: Double) -> Bool {
        width < height || width < sidebarCutoff
    }

    /// Whether the Board's bar offers Filter (`docs/design-to-swiftui.md` §6): a regular-width bar
    /// has room for it, a compact horizontal bar keeps New Card alone, and the iPhone Duo's
    /// vertical bar, compact as it is, has room down the side.
    public static func boardBarShowsFilter(isCompact: Bool, barIsVertical: Bool) -> Bool {
        !isCompact || barIsVertical
    }

    /// How a call lays itself out on an iPhone or iPad (`docs/voice.md` §4.5).
    public enum TalkArrangement: Equatable, Sendable {
        /// A floating panel over the app, which stays usable under it.
        case panel
        /// Full screen: the face above the words, the controls at the bottom.
        case stacked
        /// Full screen in a short window: the compact face in its own column, the words and the
        /// controls beside it.
        case sideBySide
    }

    /// Where a call goes, from the window's size and size classes, never the device or its
    /// orientation: a panel in a regular-width window wider than tall (an iPad, or the iPhone Duo's
    /// inner display, in landscape), the face beside the words in a compact-height window (an
    /// iPhone, or the Duo's outer display, in landscape), full screen otherwise.
    public static func talkArrangement(width: Double, height: Double, isRegularWidth: Bool,
                                       isCompactHeight: Bool) -> TalkArrangement {
        if isRegularWidth && width > height { return .panel }
        return isCompactHeight ? .sideBySide : .stacked
    }

    /// What full-screen Talk keeps at the accessibility text sizes (`docs/voice.md` §4.5): the
    /// compact face, two whole lines of the latest words and no hint, so the words and the
    /// controls still fit; the controls keep their size and drop their labels, which the Large
    /// Content Viewer shows instead.
    public struct TalkScreenStyle: Equatable, Sendable {
        public var compactFace: Bool
        public var showsHint: Bool
        /// How many lines of the words show; `nil` leaves the screen's own limit.
        public var captionLines: Int?
        public var showsButtonLabels: Bool
        /// The Transcript pill under the captions; the top bar's button opens the same sheet.
        public var showsTranscriptPill: Bool
        /// The subagent bar above the call controls shows.
        public var hasHelperBar: Bool

        /// The room above the call's words, under the face in a full-screen call. While the
        /// subagent bar shows it gives up its room so the top bar and the controls stay inside
        /// the safe area with the Live Voice notice too (`docs/voice.md` §4.5).
        public var callTopGap: Double { compactFace ? (hasHelperBar ? 0 : 14) : 26 }
        /// The least room between the words and what follows them (a card, the bar, the
        /// controls). The subagent bar gives up 10 pt more of it for its gap above the call
        /// buttons (`docs/voice.md` §4.5).
        public var callSpacingMin: Double { hasHelperBar ? 2 : 12 }

        public init(compactFace: Bool, showsHint: Bool, captionLines: Int?, showsButtonLabels: Bool,
                    showsTranscriptPill: Bool = true, hasHelperBar: Bool = false) {
            self.compactFace = compactFace
            self.showsHint = showsHint
            self.captionLines = captionLines
            self.showsButtonLabels = showsButtonLabels
            self.showsTranscriptPill = showsTranscriptPill
            self.hasHelperBar = hasHelperBar
        }

        /// - Parameters:
        ///   - arrangement: where the call is.
        ///   - needsRoom: a card or an ask shares the screen, which shrinks the face at any size.
        ///   - showsCard: a card shares it with the captions; beside the face, in a short window,
        ///     the hint and the Transcript pill leave it their room.
        ///   - isAccessibilitySize: the text is at one of the accessibility sizes.
        ///   - hasHelperBar: the subagent bar above the call controls shows, which always gives
        ///     the call the compact face so the top bar and the controls stay on screen.
        public init(arrangement: TalkArrangement, needsRoom: Bool, showsCard: Bool = false,
                    isAccessibilitySize: Bool, hasHelperBar: Bool = false) {
            let condensed = isAccessibilitySize && arrangement != .panel
            let cardIsTight = showsCard && arrangement == .sideBySide
            self.init(
                compactFace: needsRoom || condensed || arrangement == .sideBySide || hasHelperBar,
                showsHint: !condensed && !cardIsTight,
                captionLines: condensed ? 2 : nil,
                showsButtonLabels: !condensed,
                showsTranscriptPill: !cardIsTight,
                hasHelperBar: hasHelperBar
            )
        }
    }

    /// Where the Inspector opens on an iPhone or iPad (`docs/inspector.md` §1).
    public enum InspectorPlacement: Equatable, Sendable {
        /// A column beside the chat.
        case column
        /// A centered form sheet at its full height.
        case formSheet
        /// A sheet from the bottom that rests at medium height, so the chat stays readable above
        /// it; it starts at its full height at the accessibility text sizes.
        case sheet(startsLarge: Bool)
    }

    /// The Inspector beside the chat in a regular-width window wider than tall and at least 700 pt
    /// wide (an iPad, or the iPhone Duo's inner display, in landscape); a centered form sheet in
    /// any other regular-width window (the same, in portrait); a sheet from the bottom in a
    /// compact-width one (an iPhone, the Duo's outer display, a Split View half).
    public static func inspectorPlacement(width: Double, height: Double, isRegularWidth: Bool,
                                          isAccessibilitySize: Bool) -> InspectorPlacement {
        guard isRegularWidth else { return .sheet(startsLarge: isAccessibilitySize) }
        return width > height && width >= sidebarCutoff ? .column : .formSheet
    }

    /// Narrower than this, the Inspector's column folds + into its … menu.
    public static let inspectorColumnFoldsNewTabBelow = 585.0

    /// Whether the Inspector's column on an iPhone or iPad moves + from its tab row into the …
    /// menu as New Tab (`docs/inspector.md` §1, design `duoInnerInspector`): the column is
    /// narrower than its ideal 600 pt, as on the iPhone Duo's inner display in landscape, where
    /// 60% of a 951 pt window gives it 570 pt and the design 405 pt, so the tabs keep their room.
    /// An iPad's column in landscape keeps its 600 pt and its +. An unmeasured column keeps +.
    public static func inspectorFoldsNewTab(columnWidth: Double) -> Bool {
        columnWidth > 0 && columnWidth < inspectorColumnFoldsNewTabBelow
    }

    /// Too narrow for the sidebar beside the chat. An unmeasured window counts as wide.
    public var isNarrow: Bool { width > 0 && width < Self.sidebarCutoff }

    /// The Inspector opens over the chat rather than beside it.
    public var inspectorOverlays: Bool { width > 0 && width < Self.inspectorCutoff }

    /// The sidebar sits beside the chat.
    public var docksSidebar: Bool { !isNarrow && !personHidSidebar && !inspectorHidSidebar }

    /// Whether the sidebar shows at all, beside the chat or over it: what View > Show/Hide Sidebar
    /// reads.
    public var showsSidebar: Bool { isNarrow ? showsSidebarOver : docksSidebar }

    /// The Inspector is beside the chat in a window under 1,400 pt, where it and the sidebar
    /// leave the chat too little room.
    private var inspectorCrowdsSidebar: Bool {
        inspectorIsOpen && !inspectorOverlays && width < Self.inspectorHidesSidebarBelow
    }

    /// The window was resized. Growing past the cutoff puts away the sidebar shown over the chat;
    /// whether it then docks is up to what the person chose. The Inspector coming beside the chat
    /// (from over it, or as the window narrows under 1,400 pt) collapses the sidebar as opening it
    /// there does; only that moment does, so a sidebar the person brought back stays.
    public mutating func resize(to newWidth: Double) {
        let crowded = inspectorCrowdsSidebar
        width = newWidth
        if !isNarrow { showsSidebarOver = false }
        if !crowded, inspectorCrowdsSidebar, docksSidebar { inspectorHidSidebar = true }
    }

    /// The sidebar button or ⌃⌘S: over the chat in a narrow window, beside it otherwise.
    public mutating func toggleSidebar() {
        if isNarrow {
            showsSidebarOver.toggle()
        } else if docksSidebar {
            personHidSidebar = true
        } else {
            personHidSidebar = false
            inspectorHidSidebar = false
        }
    }

    /// The split view reported the sidebar shown or hidden. In a wide window a change this type
    /// didn't ask for is the person's own (the system's sidebar button, dragging the divider shut).
    public mutating func sidebarChanged(shown: Bool) {
        guard !isNarrow, shown != docksSidebar else { return }
        if shown {
            personHidSidebar = false
            inspectorHidSidebar = false
        } else {
            personHidSidebar = true
        }
    }

    /// Picking a chat, clicking the chat or Esc puts the sidebar over the chat away.
    public mutating func closeSidebarOver() {
        showsSidebarOver = false
    }

    /// The Inspector opened or closed. Opening it beside the chat in a window under 1,400 pt
    /// collapses the sidebar; opening it over the chat puts away the sidebar over the chat, so one
    /// panel covers the chat at a time. Closing it brings back the sidebar it collapsed, and a
    /// resize in between never does: the sidebar docking in the same pass that the Inspector's
    /// column goes left the split view half drawn.
    public mutating func inspectorChanged(open: Bool) {
        inspectorIsOpen = open
        if open {
            if inspectorOverlays { showsSidebarOver = false }
            if inspectorCrowdsSidebar, docksSidebar { inspectorHidSidebar = true }
        } else {
            inspectorHidSidebar = false
        }
    }
}
