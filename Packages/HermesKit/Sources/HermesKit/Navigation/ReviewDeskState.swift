import Foundation

/// Pure layout and presentation state for the iPad docked Review Desk beside chat
/// (`docs/inspector.md` §1).
///
/// The desk sits beside the chat in a regular-width landscape window at least 700 pt wide
/// (`WindowLayout.inspectorPlacement == .column`), supports explicit non-drag column presets
/// (`50 / 50`, `Wide Desk`, `Expand`), and collapses to a single sheet in portrait or narrow
/// windows without duplicating active approvals or dropping the source turn anchor, held passage,
/// or unsent composer draft.
public struct ReviewDeskState: Equatable, Hashable, Sendable {
    /// Narrower than this, the Review Desk cannot dock beside chat (`WindowLayout.sidebarCutoff`).
    public static let dockingCutoff = WindowLayout.sidebarCutoff
    /// Minimum readable width kept for the chat column while docked beside the desk.
    public static let minimumChatWidth = 320.0
    /// Minimum width kept for the docked Review Desk column (`InspectorPresentation`).
    public static let minimumDeskWidth = 380.0
    /// Widest share of the window a docked Review Desk column takes before full-screen expand.
    public static let maxDockedDeskFraction = 0.60

    /// Explicit column width modes for the Review Desk (`reviewDeskColumnControls`).
    public enum ColumnPreset: String, Equatable, Hashable, CaseIterable, Sendable {
        /// Equal split between chat and Review Desk (`50 / 50`).
        case balanced
        /// Wider Review Desk beside a narrower chat column (`42%` chat / `58%` desk).
        case wideDesk
        /// Full-screen Review Desk covering the chat column (`Expand`).
        case expand

        /// Label shown on the non-drag preset pill.
        public var title: String {
            switch self {
            case .balanced: "50 / 50"
            case .wideDesk: "Wide Desk"
            case .expand: "Expand"
            }
        }

        /// Whether this preset shows the Review Desk side by side with chat.
        public var isDockedBesideChat: Bool {
            self != .expand
        }

        /// Target share of the window width given to the Review Desk column.
        public var deskWidthFraction: Double {
            switch self {
            case .balanced: 0.50
            case .wideDesk: 0.58
            case .expand: 1.0
            }
        }

        /// Target share of the window width kept for the chat column.
        public var chatWidthFraction: Double {
            1.0 - deskWidthFraction
        }
    }

    /// Window geometry and accessibility inputs that decide docking, collapse, and motion.
    public struct Viewport: Equatable, Hashable, Sendable {
        /// Full uncropped window width in points.
        public var width: Double
        /// Full uncropped window height in points (never cropped by the software keyboard).
        public var height: Double
        public var isRegularWidth: Bool
        public var isAccessibilitySize: Bool
        /// Height of the raised software keyboard inset in points (`0` when hidden).
        public var keyboardHeight: Double
        /// True when Reduce Motion or Low Power Mode requests atomic 0 ms snaps.
        public var prefersInstantTransitions: Bool

        public init(
            width: Double,
            height: Double,
            isRegularWidth: Bool,
            isAccessibilitySize: Bool = false,
            keyboardHeight: Double = 0,
            prefersInstantTransitions: Bool = false
        ) {
            let sanitizedWidth = width.isFinite ? max(0, width) : 0
            let sanitizedHeight = height.isFinite ? max(0, height) : 0
            let sanitizedKeyboard = keyboardHeight.isFinite ? max(0, keyboardHeight) : 0
            self.width = sanitizedWidth
            self.height = sanitizedHeight
            self.isRegularWidth = isRegularWidth
            self.isAccessibilitySize = isAccessibilitySize
            self.keyboardHeight = min(sanitizedKeyboard, sanitizedHeight)
            self.prefersInstantTransitions = prefersInstantTransitions
        }

        /// Visible vertical height above the software keyboard in points.
        public var visibleHeight: Double {
            max(0, height - max(0, keyboardHeight))
        }

        /// True while a software keyboard is raised over the window.
        public var isSoftwareKeyboardVisible: Bool {
            keyboardHeight.isFinite && keyboardHeight > 0
        }

        /// Base Inspector placement from full uncropped window size and size class, never device,
        /// orientation, or keyboard-cropped height.
        public var inspectorPlacement: WindowLayout.InspectorPlacement {
            WindowLayout.inspectorPlacement(
                width: width,
                height: height,
                isRegularWidth: isRegularWidth,
                isAccessibilitySize: isAccessibilitySize
            )
        }

        /// Whether this window has room to dock the Review Desk beside chat.
        public var canDockBesideChat: Bool {
            inspectorPlacement == .column
        }

        /// Atomic 0 ms snap under Reduce Motion or Low Power Mode; animated otherwise.
        public var transitionStyle: TransitionStyle {
            prefersInstantTransitions ? .instant : .animated
        }

        /// At accessibility text sizes (AX5), layout controls stack full-width vertically.
        public var stacksControlsVertically: Bool {
            isAccessibilitySize
        }
    }

    /// How a layout or preset transition animates (`docs/inspector.md` §1).
    public enum TransitionStyle: Equatable, Hashable, Sendable {
        case animated
        case instant
    }

    /// Resolved presentation of the Review Desk for the current viewport and preset.
    public enum Presentation: Equatable, Hashable, Sendable {
        /// Review Desk is closed.
        case hidden
        /// Review Desk is docked side by side beside chat with a non-expand preset.
        case docked(ColumnPreset)
        /// Review Desk fills the window in landscape while preserving chat anchor and draft.
        case fullScreen
        /// Regular-width portrait or narrow (< 700 pt) window collapsed to one centered sheet.
        case collapsedFormSheet
        /// Compact-width window collapsed to a single bottom sheet.
        case collapsedCompactSheet(startsLarge: Bool)

        public var isVisible: Bool {
            self != .hidden
        }

        public var isDocked: Bool {
            if case .docked = self { return true }
            return false
        }

        public var isFullScreen: Bool {
            self == .fullScreen
        }

        public var isCollapsed: Bool {
            switch self {
            case .collapsedFormSheet, .collapsedCompactSheet: true
            case .hidden, .docked, .fullScreen: false
            }
        }

        /// True when the Review Desk covers the chat column (full screen or modal sheet).
        public var coversChat: Bool {
            isFullScreen || isCollapsed
        }

        /// True when the Review Desk hides the split view's sidebar on iPad landscape.
        public var hidesSidebar: Bool {
            isDocked || isFullScreen
        }

        /// True when the horizontal non-drag preset pill bar (`50 / 50`, `Wide Desk`, `Expand`)
        /// is shown.
        public var showsColumnControls: Bool {
            isDocked
        }
    }

    /// Concrete column widths for the chat and Review Desk columns in points.
    public struct ColumnMetrics: Equatable, Hashable, Sendable {
        public var chatWidth: Double
        public var deskWidth: Double
        public var isSplitSideBySide: Bool

        public init(chatWidth: Double, deskWidth: Double, isSplitSideBySide: Bool) {
            self.chatWidth = chatWidth
            self.deskWidth = deskWidth
            self.isSplitSideBySide = isSplitSideBySide
        }
    }

    /// The originating chat turn and held passage anchored beside the Review Desk
    /// (`reviewDeskSourceAnchor`).
    public struct SourceTurnAnchor: Equatable, Hashable, Sendable {
        /// Stable identifier of the originating turn in the conversation.
        public var turnID: String
        /// Optional 1-based display number (for example, `4` for "Turn 4").
        public var turnNumber: Int?
        /// Scroll target identifier restored across resizes and `⌘[` return-to-source.
        public var scrollAnchorID: String
        /// Optional passage held or highlighted in the source turn.
        public var heldPassage: String?
        /// Optional explicit ID-linked Board card identifier (never title-joined).
        public var linkedBoardCardID: String?
        /// Optional explicit ID-linked checkpoint identifier.
        public var linkedCheckpointID: String?
        /// Whether the chat column holds its scroll position locked on `scrollAnchorID`.
        public var isScrollLocked: Bool

        public init(
            turnID: String,
            turnNumber: Int? = nil,
            scrollAnchorID: String? = nil,
            heldPassage: String? = nil,
            linkedBoardCardID: String? = nil,
            linkedCheckpointID: String? = nil,
            isScrollLocked: Bool = true
        ) {
            self.turnID = turnID
            self.turnNumber = turnNumber
            self.scrollAnchorID = scrollAnchorID ?? turnID
            self.heldPassage = Self.normalizedText(heldPassage)
            self.linkedBoardCardID = Self.normalizedText(linkedBoardCardID)
            self.linkedCheckpointID = Self.normalizedText(linkedCheckpointID)
            self.isScrollLocked = isScrollLocked
        }

        /// Plain header title for the source turn ("Turn 4" or "Source turn").
        public var turnTitle: String {
            if let turnNumber, turnNumber > 0 {
                return "Turn \(turnNumber)"
            }
            return "Source turn"
        }

        /// Plain button label for returning to the originating turn ("Back to Turn 4").
        public var returnButtonTitle: String {
            if let turnNumber, turnNumber > 0 {
                return "Back to Turn \(turnNumber)"
            }
            return "Back to source"
        }

        public var hasHeldPassage: Bool {
            heldPassage != nil
        }

        fileprivate static func normalizedText(_ text: String?) -> String? {
            guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
    }

    /// Metadata for the composer draft chip preserved across Review Desk transitions
    /// (`reviewDeskSourceAnchor`).
    public struct PreservedDraftChip: Equatable, Hashable, Sendable {
        /// Exact unsent composer text.
        public var text: String
        /// Optional UTF-16 cursor or selection offset preserved across resizes.
        public var selectionOffset: Int?
        /// Number of staged attachments kept with the draft.
        public var attachmentCount: Int

        public init?(text: String, selectionOffset: Int? = nil, attachmentCount: Int = 0) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let clampedAttachments = max(0, attachmentCount)
            guard !trimmed.isEmpty || clampedAttachments > 0 else { return nil }
            self.text = text
            self.selectionOffset = selectionOffset.map { max(0, min($0, text.utf16.count)) }
            self.attachmentCount = clampedAttachments
        }

        /// Single-line preview text for the chip, cleanly truncated when long.
        public func previewText(maxCharacters: Int = 60) -> String {
            let collapsed = text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            guard !collapsed.isEmpty else {
                return attachmentCount == 1 ? "1 attachment kept" : "\(attachmentCount) attachments kept"
            }
            let limit = max(1, maxCharacters)
            if collapsed.count <= limit {
                return collapsed
            }
            let prefix = collapsed.prefix(limit).trimmingCharacters(in: .whitespaces)
            return "\(prefix)…"
        }
    }

    /// A pending approval or decision waiting on the person in this chat.
    public struct ActiveDecision: Equatable, Hashable, Sendable {
        /// Gateway request identifier bound to the card the person sees.
        public var id: String
        /// Optional short summary label.
        public var summary: String?
        /// True for flagged (`smart_denied`) commands that must be answered on their card in chat.
        public var isFlagged: Bool

        public init(id: String, summary: String? = nil, isFlagged: Bool = false) {
            self.id = id
            self.summary = SourceTurnAnchor.normalizedText(summary)
            self.isFlagged = isFlagged
        }
    }

    /// Surface that can host a decision card.
    public enum DecisionSurface: Equatable, Hashable, Sendable {
        case chat
        case reviewDesk
    }

    /// Enforces the single-decision-instance invariant across docked, full-screen, and collapsed
    /// presentations (`reviewDeskSingleDecisionBanner`).
    public struct DecisionRouting: Equatable, Hashable, Sendable {
        /// Identifier of the active decision, or `nil` when none is pending.
        public var decisionID: String?
        /// The sole surface permitted to render the interactive decision card.
        /// Always `.chat` while a decision is active so the card is never duplicated.
        public var interactiveCardOwner: DecisionSurface?
        /// Whether the collapsed Review Desk sheet shows the single non-interactive notice banner
        /// stating that the active approval stays anchored in chat.
        public var showsSingleDecisionBannerInDesk: Bool
        /// True when the active decision card in chat is currently covered by the Review Desk.
        public var hasOccludedDecisionInChat: Bool

        /// Number of active interactive decision cards rendered across all surfaces (0 or 1).
        public var interactiveCardCount: Int {
            interactiveCardOwner == nil ? 0 : 1
        }

        /// Number of single-decision notice banners rendered across all surfaces (0 or 1).
        public var decisionBannerCount: Int {
            showsSingleDecisionBannerInDesk ? 1 : 0
        }
    }

    /// Live Voice / Talk call state coexisting with the Review Desk (`CallViews.swift`).
    public enum LiveCallState: Equatable, Hashable, Sendable {
        case inactive
        case minimized
        case expanded
    }

    /// Where the single minimized `callPill` renders so it stays reachable without duplication.
    public enum CallPillPlacement: Equatable, Hashable, Sendable {
        case hidden
        /// Chat column's top safe-area inset (desk hidden, docked side by side, or collapsed sheet).
        case chatTopInset
        /// Compact badge inside the full-screen Review Desk header (`ipadReviewDeskFullScreen`).
        case fullScreenDeskHeader
    }

    /// External keyboard commands supported by the iPad Review Desk.
    public enum KeyboardCommand: String, Equatable, Hashable, CaseIterable, Sendable {
        /// `⌥⌘I`: show or hide the Review Desk.
        case toggleDesk
        /// `⌃⌘F`: toggle between docked side by side and full screen.
        case toggleFullScreen
        /// `⌘[`: jump focus and scroll back to the originating source turn.
        case returnToSource
        /// `Esc`: close the Review Desk.
        case closeDesk

        /// Human-readable shortcut keycap display.
        public var shortcutDisplay: String {
            switch self {
            case .toggleDesk: "⌥⌘I"
            case .toggleFullScreen: "⌃⌘F"
            case .returnToSource: "⌘["
            case .closeDesk: "Esc"
            }
        }
    }

    /// One keyboard shortcut hint rendered in the Review Desk bar or footer.
    public struct KeyboardHint: Equatable, Hashable, Sendable {
        public var command: KeyboardCommand
        public var label: String

        public init(command: KeyboardCommand, label: String) {
            self.command = command
            self.label = label
        }

        public var displayText: String {
            "\(command.shortcutDisplay) \(label)"
        }
    }

    /// Result of handling an external keyboard command.
    public enum CommandEffect: Equatable, Hashable, Sendable {
        case ignored
        case deskOpened(Presentation)
        case deskClosed
        case presetChanged(ColumnPreset, Presentation)
        case returnedToSource(SourceTurnAnchor, Presentation)
    }

    /// Full outcome of a keyboard command, including the required transition style.
    public struct CommandOutcome: Equatable, Hashable, Sendable {
        public var effect: CommandEffect
        public var transition: TransitionStyle
        public var didChangePresentation: Bool

        public init(effect: CommandEffect, transition: TransitionStyle, didChangePresentation: Bool) {
            self.effect = effect
            self.transition = transition
            self.didChangePresentation = didChangePresentation
        }
    }

    /// Current window geometry, keyboard visibility, accessibility size, and motion preference.
    public private(set) var viewport: Viewport
    /// Whether the Review Desk is open (docked, full screen, or collapsed sheet).
    public private(set) var isPresented: Bool
    /// The active preset chosen by the person (`50 / 50`, `Wide Desk`, or `Expand`).
    public private(set) var selectedPreset: ColumnPreset
    /// The last non-expand docked preset (`50 / 50` or `Wide Desk`), restored when leaving full screen.
    public private(set) var lastDockedPreset: ColumnPreset
    /// Originating chat turn, scroll anchor, and held passage preserved across transitions.
    public private(set) var sourceAnchor: SourceTurnAnchor?
    /// Active unsent composer draft chip preserved across transitions.
    public private(set) var composerDraft: PreservedDraftChip?
    /// Single authoritative pending decision in chat, if any.
    public private(set) var activeDecision: ActiveDecision?
    /// Coexisting Live Voice / Talk call state.
    public private(set) var liveCallState: LiveCallState

    public init(
        viewport: Viewport,
        isPresented: Bool = false,
        preset: ColumnPreset = .balanced,
        sourceAnchor: SourceTurnAnchor? = nil,
        composerDraft: PreservedDraftChip? = nil,
        activeDecision: ActiveDecision? = nil,
        liveCallState: LiveCallState = .inactive
    ) {
        self.viewport = viewport
        self.isPresented = isPresented
        self.selectedPreset = preset
        self.lastDockedPreset = preset.isDockedBesideChat ? preset : .balanced
        self.sourceAnchor = sourceAnchor
        self.composerDraft = composerDraft
        self.activeDecision = activeDecision
        self.liveCallState = liveCallState
    }

    // MARK: - Derived layout and invariants

    /// Effective presentation for the current viewport and preset.
    public var presentation: Presentation {
        guard isPresented else { return .hidden }
        switch viewport.inspectorPlacement {
        case .column:
            return selectedPreset == .expand ? .fullScreen : .docked(selectedPreset)
        case .formSheet:
            return .collapsedFormSheet
        case .sheet(let startsLarge):
            return .collapsedCompactSheet(startsLarge: startsLarge)
        }
    }

    /// Computed chat and Review Desk column widths in points.
    public var columnMetrics: ColumnMetrics {
        let totalWidth = viewport.width
        switch presentation {
        case .hidden, .collapsedFormSheet, .collapsedCompactSheet:
            return ColumnMetrics(chatWidth: totalWidth, deskWidth: 0, isSplitSideBySide: false)
        case .fullScreen:
            return ColumnMetrics(chatWidth: 0, deskWidth: totalWidth, isSplitSideBySide: false)
        case .docked(let preset):
            let desiredDesk = totalWidth * preset.deskWidthFraction
            let maxAllowedDesk = max(
                Self.minimumDeskWidth,
                min(totalWidth * Self.maxDockedDeskFraction, totalWidth - Self.minimumChatWidth)
            )
            let clampedDesk = min(max(desiredDesk, Self.minimumDeskWidth), maxAllowedDesk)
            let deskWidth = min(totalWidth, clampedDesk)
            let chatWidth = max(0, totalWidth - deskWidth)
            return ColumnMetrics(chatWidth: chatWidth, deskWidth: deskWidth, isSplitSideBySide: true)
        }
    }

    /// Single-decision-instance routing across chat and Review Desk.
    public var decisionRouting: DecisionRouting {
        guard let activeDecision else {
            return DecisionRouting(
                decisionID: nil,
                interactiveCardOwner: nil,
                showsSingleDecisionBannerInDesk: false,
                hasOccludedDecisionInChat: false
            )
        }
        let currentPresentation = presentation
        return DecisionRouting(
            decisionID: activeDecision.id,
            interactiveCardOwner: .chat,
            showsSingleDecisionBannerInDesk: currentPresentation.isCollapsed,
            hasOccludedDecisionInChat: currentPresentation.coversChat
        )
    }

    /// Single placement for the minimized Talk `callPill` so it never disappears or duplicates.
    public var callPillPlacement: CallPillPlacement {
        guard liveCallState == .minimized else { return .hidden }
        return presentation == .fullScreen ? .fullScreenDeskHeader : .chatTopInset
    }

    /// Number of rendered minimized `callPill` instances (always 0 or 1).
    public var callPillCount: Int {
        callPillPlacement == .hidden ? 0 : 1
    }

    /// Transition style for the current Reduce Motion / Low Power Mode state.
    public var transitionStyle: TransitionStyle {
        viewport.transitionStyle
    }

    /// External keyboard hints matching the current presentation (`reviewDeskColumnControls`).
    /// Only advertises `⌘[ Source` when a source turn anchor is present.
    public var keyboardHints: [KeyboardHint] {
        switch presentation {
        case .hidden:
            return []
        case .docked:
            var hints = [
                KeyboardHint(command: .toggleDesk, label: "Desk"),
                KeyboardHint(command: .toggleFullScreen, label: "Full"),
            ]
            if sourceAnchor != nil {
                hints.append(KeyboardHint(command: .returnToSource, label: "Source"))
            }
            return hints
        case .fullScreen:
            var hints = [
                KeyboardHint(command: .toggleFullScreen, label: "Dock"),
            ]
            if sourceAnchor != nil {
                hints.append(KeyboardHint(command: .returnToSource, label: "Source"))
            }
            hints.append(KeyboardHint(command: .closeDesk, label: "Close"))
            return hints
        case .collapsedFormSheet, .collapsedCompactSheet:
            var hints: [KeyboardHint] = []
            if sourceAnchor != nil {
                hints.append(KeyboardHint(command: .returnToSource, label: "Source"))
            }
            hints.append(KeyboardHint(command: .closeDesk, label: "Close"))
            return hints
        }
    }

    /// Formatted keyboard hint bar summary (`"⌥⌘I Desk · ⌃⌘F Full · ⌘[ Source"`).
    public var keyboardHintSummary: String {
        keyboardHints.map(\.displayText).joined(separator: " · ")
    }

    // MARK: - State transitions

    /// Updates window geometry, keyboard state, or accessibility preferences while preserving
    /// source turn anchor, held passage, draft chip, active decision, and docked preset memory.
    @discardableResult
    public mutating func updateViewport(_ newViewport: Viewport) -> TransitionStyle {
        viewport = newViewport
        return newViewport.transitionStyle
    }

    /// Opens the Review Desk, optionally anchoring it to a source turn and preset.
    @discardableResult
    public mutating func open(
        anchor: SourceTurnAnchor? = nil,
        preset: ColumnPreset? = nil
    ) -> TransitionStyle {
        if let anchor {
            sourceAnchor = anchor
        }
        if let preset {
            applyPreset(preset)
        }
        isPresented = true
        return viewport.transitionStyle
    }

    /// Closes the Review Desk while preserving the source anchor, composer draft, active decision,
    /// and last docked preset so reopening docks cleanly beside chat.
    @discardableResult
    public mutating func close() -> TransitionStyle {
        isPresented = false
        if selectedPreset == .expand {
            selectedPreset = lastDockedPreset
        }
        return viewport.transitionStyle
    }

    /// Selects a column width preset (`50 / 50`, `Wide Desk`, `Expand`) without disturbing
    /// scroll anchor, held passage, composer draft, or pending decisions.
    @discardableResult
    public mutating func selectPreset(_ preset: ColumnPreset) -> TransitionStyle {
        applyPreset(preset)
        return viewport.transitionStyle
    }

    /// Returns from full screen back to the last docked preset (`50 / 50` or `Wide Desk`).
    @discardableResult
    public mutating func dockBesideChat() -> TransitionStyle {
        selectedPreset = lastDockedPreset
        return viewport.transitionStyle
    }

    /// Updates the originating source turn anchor.
    public mutating func updateSourceAnchor(_ anchor: SourceTurnAnchor?) {
        sourceAnchor = anchor
    }

    /// Updates the held passage highlight on the current source turn anchor, if one is set.
    public mutating func updateHeldPassage(_ passage: String?) {
        guard var anchor = sourceAnchor else { return }
        anchor.heldPassage = SourceTurnAnchor.normalizedText(passage)
        sourceAnchor = anchor
    }

    /// Updates the preserved composer draft metadata; clearing text and attachments removes the chip.
    public mutating func updateComposerDraft(
        text: String,
        selectionOffset: Int? = nil,
        attachmentCount: Int = 0
    ) {
        composerDraft = PreservedDraftChip(
            text: text,
            selectionOffset: selectionOffset,
            attachmentCount: attachmentCount
        )
    }

    /// Records the single authoritative pending decision for this chat (idempotent by ID).
    public mutating func setActiveDecision(_ decision: ActiveDecision?) {
        activeDecision = decision
    }

    /// Clears the active decision only if its ID matches the decision the person answered.
    @discardableResult
    public mutating func resolveDecision(id: String) -> Bool {
        guard activeDecision?.id == id else { return false }
        activeDecision = nil
        return true
    }

    /// Updates the coexisting Live Voice / Talk call state.
    public mutating func updateLiveCall(_ state: LiveCallState) {
        liveCallState = state
    }

    /// Handles an external keyboard command deterministically.
    @discardableResult
    public mutating func handle(_ command: KeyboardCommand) -> CommandOutcome {
        let transition = viewport.transitionStyle
        let before = presentation
        switch command {
        case .toggleDesk:
            if isPresented {
                _ = close()
                return CommandOutcome(
                    effect: .deskClosed,
                    transition: transition,
                    didChangePresentation: presentation != before
                )
            } else {
                isPresented = true
                return CommandOutcome(
                    effect: .deskOpened(presentation),
                    transition: transition,
                    didChangePresentation: presentation != before
                )
            }

        case .toggleFullScreen:
            guard isPresented, viewport.canDockBesideChat else {
                return CommandOutcome(
                    effect: .ignored,
                    transition: transition,
                    didChangePresentation: false
                )
            }
            if selectedPreset == .expand {
                selectedPreset = lastDockedPreset
            } else {
                lastDockedPreset = selectedPreset
                selectedPreset = .expand
            }
            let after = presentation
            return CommandOutcome(
                effect: .presetChanged(selectedPreset, after),
                transition: transition,
                didChangePresentation: after != before
            )

        case .returnToSource:
            guard let anchor = sourceAnchor else {
                return CommandOutcome(
                    effect: .ignored,
                    transition: transition,
                    didChangePresentation: false
                )
            }
            if isPresented {
                if presentation == .fullScreen {
                    selectedPreset = lastDockedPreset
                } else if presentation.isCollapsed {
                    _ = close()
                }
            }
            let after = presentation
            return CommandOutcome(
                effect: .returnedToSource(anchor, after),
                transition: transition,
                didChangePresentation: after != before
            )

        case .closeDesk:
            guard isPresented else {
                return CommandOutcome(
                    effect: .ignored,
                    transition: transition,
                    didChangePresentation: false
                )
            }
            _ = close()
            return CommandOutcome(
                effect: .deskClosed,
                transition: transition,
                didChangePresentation: presentation != before
            )
        }
    }

    private mutating func applyPreset(_ preset: ColumnPreset) {
        if preset.isDockedBesideChat {
            lastDockedPreset = preset
        }
        selectedPreset = preset
    }
}

extension ReviewDeskState.SourceTurnAnchor {
    /// The longest held passage the source card shows, in characters.
    public static let passageLimit = 160

    /// The reply whose changes the Review Desk shows, found in the chat's rows by its changes key
    /// (`AssistantTurn.changesKey`), so ⌘[ and Back to Turn N land on it (`docs/inspector.md` §1a).
    /// It's numbered only when the rows start at the chat's first reply (`countsFromStart`): a
    /// chat with earlier messages still to load would number it wrong. The held passage is the
    /// start of the reply's answer as plain text on one line: its Markdown marks would read as
    /// stray symbols in the card.
    public static func changes(
        _ key: String,
        in rows: [TranscriptItem],
        countsFromStart: Bool
    ) -> Self? {
        var replies = 0
        for row in rows {
            guard case .assistant(let turn) = row else { continue }
            replies += 1
            guard turn.changesKey == key else { continue }
            return Self(
                turnID: turn.id,
                turnNumber: countsFromStart ? replies : nil,
                scrollAnchorID: row.id,
                heldPassage: passage(of: turn.answer),
                isScrollLocked: false
            )
        }
        return nil
    }

    private static func passage(of answer: String) -> String? {
        let words = CompactionSummary.plainText(answer).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        guard words.count > passageLimit else { return words }
        let cut = words.prefix(passageLimit)
        let atWord = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return atWord.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}
