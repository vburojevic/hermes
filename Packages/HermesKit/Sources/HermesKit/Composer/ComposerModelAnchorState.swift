import Foundation

/// How Send delivers a message while a turn runs (`docs/follow-ups.md`, `blocks/polish-composer.elyx`
/// `composerModelAnchorBusy`). Mirrors the five busy follow-up modes so HermesKit and the app share
/// one pure model.
public enum ComposerBusySendIntent: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// Hermes reads it after the current step and keeps going (`session.steer`).
    case steer
    /// Stops the current step and changes course (`session.redirect`).
    case redirect
    /// Waits in the queue tray and goes as the next turn (`prompt.submit {queued: true}`).
    case sendNext
    /// A quick answer on the side; the turn keeps going (`prompt.btw`).
    case askAside
    /// Another Hermes works on it; the result lands here (`prompt.background`).
    case background

    public var id: String { rawValue }

    /// The bottom anchor chip's label.
    public var title: String {
        switch self {
        case .steer: String(localized: "Steer")
        case .redirect: String(localized: "Redirect")
        case .sendNext: String(localized: "Send Next")
        case .askAside: String(localized: "Ask Aside")
        case .background: String(localized: "Background")
        }
    }

    /// The menu's label (`Background` expands to `Run in Background`).
    public var menuTitle: String {
        self == .background ? String(localized: "Run in Background") : title
    }

    /// Plain-language explanation of what this send intent does.
    public var detail: String {
        switch self {
        case .steer: String(localized: "Hermes reads it after the current step and keeps going.")
        case .redirect: String(localized: "Stops the current step and changes course.")
        case .sendNext: String(localized: "Waits until this reply is done, then sends it.")
        case .askAside: String(localized: "A quick answer on the side; this reply keeps going.")
        case .background: String(localized: "Another Hermes works on it; the result lands here.")
        }
    }

    /// SF Symbol name for the intent chip and menu row.
    public var symbol: String {
        switch self {
        case .steer: "arrow.turn.up.right"
        case .redirect: "arrow.uturn.left"
        case .sendNext: "clock"
        case .askAside: "questionmark.bubble"
        case .background: "rectangle.stack"
        }
    }

    /// `display.busy_input_mode` wire value for modes that can serve as a gateway default.
    public var busyInputMode: String? {
        switch self {
        case .steer: "steer"
        case .redirect: "interrupt"
        case .sendNext: "queue"
        case .askAside, .background: nil
        }
    }

    public init?(busyInputMode: String) {
        switch busyInputMode {
        case "steer": self = .steer
        case "interrupt": self = .redirect
        case "queue": self = .sendNext
        default: return nil
        }
    }
}

/// Human-readable formatting for model ids, compact anchor names, and context windows
/// (`blocks/polish-composer.elyx` `modelEffortAnchor`, `modelEffortPopover`).
public enum ComposerModelNaming {
    /// Human display name for a model id: `anthropic/claude-sonnet-4.6` → `"Claude Sonnet 4.6"`.
    public static func displayName(for modelID: String) -> String {
        let trimmed = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let last = trimmed.split(separator: "/").last.map(String.init) ?? trimmed
        let words = last.split(whereSeparator: { $0 == "-" || $0 == "_" }).map { word -> String in
            let lower = word.lowercased()
            if ["gpt", "glm", "ai"].contains(lower) { return lower.uppercased() }
            if word.first?.isNumber == true { return String(word) }
            return word.prefix(1).uppercased() + word.dropFirst()
        }
        return words.joined(separator: " ")
    }

    /// Compact label for the bottom composer anchor pill: `"Claude Sonnet 4.6"` → `"Sonnet 4.6"`.
    public static func shortAnchorName(for modelID: String) -> String {
        let full = displayName(for: modelID)
        if full.hasPrefix("Claude "), full.count > 7 {
            return String(full.dropFirst(7))
        }
        return full
    }

    /// Human-readable context window label: `200_000` → `"200K context"`, `1_000_000` → `"1M context"`.
    public static func contextWindowLabel(for tokens: Int?) -> String? {
        guard let tokens, tokens > 0 else { return nil }
        if tokens >= 1_000_000 {
            let whole = tokens / 1_000_000
            let tenths = (tokens % 1_000_000) / 100_000
            if tokens % 1_000_000 == 0 || tenths == 0 {
                return String(localized: "\(whole)M context")
            }
            return String(localized: "\(whole).\(tenths)M context")
        }
        if tokens >= 1_000 {
            let thousands = tokens / 1_000
            return String(localized: "\(thousands)K context")
        }
        return String(localized: "\(tokens) context")
    }
}

/// One labeled discrete effort stop in the scoped Model & Effort popover
/// (`blocks/polish-composer.elyx` `effortTrack`, `effortExplain`).
public struct ComposerEffortStop: Hashable, Identifiable, Sendable {
    public var level: ReasoningEffort
    /// Compact label for the bottom anchor pill and segmented effort track (`"Off"`, `"Med"`, `"High"`).
    public var shortLabel: String
    /// Full label for popover headers and AX5 stacked rows (`"Off"`, `"Medium"`, `"Extra High"`).
    public var fullLabel: String
    /// Plain-language explanation shown beneath the effort stops.
    public var explanation: String
    public var isSelected: Bool

    public var id: ReasoningEffort { level }

    public init(level: ReasoningEffort, shortLabel: String, fullLabel: String, explanation: String, isSelected: Bool) {
        self.level = level
        self.shortLabel = shortLabel
        self.fullLabel = fullLabel
        self.explanation = explanation
        self.isSelected = isSelected
    }

    public static func shortLabel(for level: ReasoningEffort) -> String {
        switch level {
        case .off: String(localized: "Off")
        case .minimal: String(localized: "Min")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Med")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Max")
        }
    }

    public static func fullLabel(for level: ReasoningEffort) -> String {
        switch level {
        case .off: String(localized: "Off")
        case .minimal: String(localized: "Minimal")
        case .low: String(localized: "Low")
        case .medium: String(localized: "Medium")
        case .high: String(localized: "High")
        case .xhigh: String(localized: "Extra High")
        case .max: String(localized: "Max")
        }
    }

    public static func explanation(for level: ReasoningEffort) -> String {
        switch level {
        case .off: String(localized: "Replies directly with no extended thinking.")
        case .minimal: String(localized: "Quickest check before answering.")
        case .low: String(localized: "Light reasoning for fast, simple tasks.")
        case .medium: String(localized: "Balanced reasoning for everyday coding and questions.")
        case .high: String(localized: "Thinks deeper through multi-file edits and hard bugs.")
        case .xhigh: String(localized: "Deepest step-by-step analysis before acting.")
        case .max: String(localized: "Maximum reasoning budget for the hardest problems.")
        }
    }

    public static var autoLabel: String {
        String(localized: "Auto")
    }

    public static var autoExplanation: String {
        String(localized: "Lets Hermes choose how much to think for each message.")
    }

    /// Resolves Hermes 1.0 declared stops (`Off` + declared levels, or `Off` + the full ladder when
    /// none are declared) and marks the clamped active stop selected.
    public static func resolvedStops(declared: [String]?, selected: ReasoningEffort?) -> (selected: ReasoningEffort?, stops: [ComposerEffortStop]) {
        let offered = ReasoningEffort.offered(declared: declared)
        let effective = selected?.clamped(to: declared)
        let stops = offered.map { level in
            ComposerEffortStop(
                level: level,
                shortLabel: shortLabel(for: level),
                fullLabel: fullLabel(for: level),
                explanation: explanation(for: level),
                isSelected: effective == level
            )
        }
        return (effective, stops)
    }
}

/// Pure resolved state for the unified bottom composer Model & Effort anchor and its scoped popover
/// (`blocks/polish-composer.elyx`, `docs/polish-wave1.md` §1A).
///
/// While idle, the anchor shows the active model's short label and effort stop (with an inherited
/// Bot indicator in Bot Chats, or a caution state when the active provider is unavailable). While a
/// turn runs, the exact same bottom anchor slot switches cleanly to explicit busy send intent
/// (`Steer` / `Redirect` / `Send Next` / `Ask Aside`).
public struct ComposerModelAnchorState: Equatable, Sendable {
    /// Which chat baseline the composer is scoped to.
    public enum ScopeContext: Equatable, Sendable {
        /// Standard gateway chat backed by the gateway/device default.
        case chat(gatewayDefault: ModelSelection?, defaultEffort: ReasoningEffort?)
        /// Bot Chat backed by a Bot profile's configured default model and effort.
        case bot(name: String, defaultModel: ModelSelection?, defaultEffort: ReasoningEffort?)

        public var defaultModel: ModelSelection? {
            switch self {
            case .chat(let model, _): model
            case .bot(_, let model, _): model
            }
        }

        public var defaultEffort: ReasoningEffort? {
            switch self {
            case .chat(_, let effort): effort
            case .bot(_, _, let effort): effort
            }
        }

        public var botName: String? {
            if case .bot(let name, _, _) = self { return name }
            return nil
        }
    }

    /// A candidate favorite model supplied by preferences or featured lists.
    public struct FavoriteInput: Hashable, Sendable {
        public var selection: ModelSelection
        public var contextWindowTokens: Int?

        public init(selection: ModelSelection, contextWindowTokens: Int? = nil) {
            self.selection = selection
            self.contextWindowTokens = contextWindowTokens
        }
    }

    /// All pure inputs needed to resolve the bottom anchor and scoped popover.
    public struct Input: Equatable, Sendable {
        public var isTurnRunning: Bool
        public var isEditingQueued: Bool
        public var busyIntent: ComposerBusySendIntent
        public var availableBusyIntents: [ComposerBusySendIntent]
        /// Explicit model override for this chat; `nil` uses `scope.defaultModel` or `modelOptions` default.
        public var chatModelOverride: ModelSelection?
        /// Explicit effort chosen for this chat; `nil` inherits `scope.defaultEffort` (or Auto when both are `nil`).
        public var requestedEffort: ReasoningEffort?
        /// Whether the person explicitly changed effort away from the inherited baseline in this chat.
        public var hasExplicitEffortOverride: Bool
        public var scope: ScopeContext
        public var modelOptions: ModelOptions?
        public var favorites: [FavoriteInput]
        public var activeContextWindowTokens: Int?
        /// Which model ``activeContextWindowTokens`` was measured for. Defaults to the initial
        /// active selection when ``activeContextWindowTokens`` is provided; retained across model
        /// switches and resets and filtered against the active selection at resolution time.
        public var activeContextWindowSelection: ModelSelection?
        /// Explicit unavailable reason (for example, provider unreachable or key expired) in addition
        /// to `modelOptions` reporting `authenticated == false` or `unavailableModels`.
        public var providerUnavailableReason: String?
        /// Which provider slug/name ``providerUnavailableReason`` applies to. Defaults to the
        /// initial active provider; retained until provider state updates and filtered by provider
        /// when resolving the active anchor and favorites.
        public var providerUnavailableProvider: String?
        /// Fallback label shown before any model or gateway default has loaded.
        public var fallbackTitle: String

        public init(
            isTurnRunning: Bool = false,
            isEditingQueued: Bool = false,
            busyIntent: ComposerBusySendIntent = .steer,
            availableBusyIntents: [ComposerBusySendIntent] = [.steer, .redirect, .sendNext, .askAside],
            chatModelOverride: ModelSelection? = nil,
            requestedEffort: ReasoningEffort? = nil,
            hasExplicitEffortOverride: Bool = false,
            scope: ScopeContext = .chat(gatewayDefault: nil, defaultEffort: nil),
            modelOptions: ModelOptions? = nil,
            favorites: [FavoriteInput] = [],
            activeContextWindowTokens: Int? = nil,
            activeContextWindowSelection: ModelSelection? = nil,
            providerUnavailableReason: String? = nil,
            providerUnavailableProvider: String? = nil,
            fallbackTitle: String = "Hermes"
        ) {
            self.isTurnRunning = isTurnRunning
            self.isEditingQueued = isEditingQueued
            self.busyIntent = busyIntent
            self.availableBusyIntents = availableBusyIntents
            self.chatModelOverride = chatModelOverride
            self.requestedEffort = requestedEffort
            self.hasExplicitEffortOverride = hasExplicitEffortOverride
            self.scope = scope
            self.modelOptions = modelOptions
            self.favorites = favorites
            self.activeContextWindowTokens = activeContextWindowTokens
            self.activeContextWindowSelection = activeContextWindowSelection
            self.providerUnavailableReason = providerUnavailableReason
            self.providerUnavailableProvider = providerUnavailableProvider
            self.fallbackTitle = fallbackTitle

            let initialActive = self.resolvedActiveModel
            if self.activeContextWindowTokens != nil, self.activeContextWindowSelection == nil {
                self.activeContextWindowSelection = initialActive
            }
            let trimmedReason = providerUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedReason.isEmpty, (providerUnavailableProvider?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) {
                let explicit = initialActive?.provider.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !explicit.isEmpty {
                    self.providerUnavailableProvider = explicit
                } else {
                    self.providerUnavailableProvider = ComposerModelAnchorState.resolveProvider(for: initialActive, in: modelOptions)?.slug
                }
            }
        }

        /// Returns a copy after selecting a model in the scoped popover. Effort clamping to the
        /// newly selected model's Hermes 1.0 declared stops is computed non-destructively at
        /// resolution time so switching back preserves the chat's chosen effort.
        public func selectingModel(_ selection: ModelSelection) -> Input {
            var copy = self
            let baseline = resolvedBaselineModel
            if let baseline, Self.sameSelection(selection, baseline, in: modelOptions) {
                copy.chatModelOverride = nil
            } else {
                copy.chatModelOverride = selection
            }
            return copy
        }

        /// Returns a copy after selecting a discrete effort stop (`nil` restores Auto).
        public func selectingEffort(_ effort: ReasoningEffort?) -> Input {
            var copy = self
            let active = copy.resolvedActiveModel
            let declared = ComposerModelAnchorState.resolveDeclaredEfforts(for: active, in: copy.modelOptions)
            let clamped = effort?.clamped(to: declared)
            copy.requestedEffort = clamped
            copy.hasExplicitEffortOverride = clamped != copy.scope.defaultEffort
            return copy
        }

        /// Promotes the current chat model and effort to the scope default (`Set as Default` /
        /// `Save to <Bot>`), clearing the per-chat override state.
        public func settingAsDefault() -> (input: Input, savedModel: ModelSelection?, savedEffort: ReasoningEffort?) {
            let activeModel = resolvedActiveModel
            let activeEffort = effectiveRequestedEffort?.clamped(
                to: ComposerModelAnchorState.resolveDeclaredEfforts(for: activeModel, in: modelOptions)
            )
            var copy = self
            copy.chatModelOverride = nil
            copy.requestedEffort = nil
            copy.hasExplicitEffortOverride = false
            switch copy.scope {
            case .chat:
                copy.scope = .chat(gatewayDefault: activeModel, defaultEffort: activeEffort)
            case .bot(let name, _, _):
                copy.scope = .bot(name: name, defaultModel: activeModel, defaultEffort: activeEffort)
            }
            return (copy, activeModel, activeEffort)
        }

        /// Resets the chat back to its scope default (`Reset to Default` / `Use <Bot>'s Default`),
        /// clearing any per-chat model/effort overrides while preserving scoped provider/context
        /// metadata for filtering at resolution time.
        public func resettingToDefault() -> Input {
            var copy = self
            copy.chatModelOverride = nil
            copy.requestedEffort = nil
            copy.hasExplicitEffortOverride = false
            return copy
        }

        var resolvedBaselineModel: ModelSelection? {
            if let baseline = scope.defaultModel { return baseline }
            if let model = modelOptions?.model, !model.isEmpty {
                return ModelSelection(provider: modelOptions?.provider ?? "", model: model)
            }
            return nil
        }

        var resolvedActiveModel: ModelSelection? {
            chatModelOverride ?? resolvedBaselineModel
        }

        var effectiveRequestedEffort: ReasoningEffort? {
            hasExplicitEffortOverride ? requestedEffort : (requestedEffort ?? scope.defaultEffort)
        }

        static func sameSelection(_ lhs: ModelSelection, _ rhs: ModelSelection, in options: ModelOptions? = nil) -> Bool {
            guard lhs.model == rhs.model else { return false }
            let leftProvider = lhs.provider.trimmingCharacters(in: .whitespacesAndNewlines)
            let rightProvider = rhs.provider.trimmingCharacters(in: .whitespacesAndNewlines)
            if leftProvider.isEmpty && rightProvider.isEmpty { return true }
            guard !leftProvider.isEmpty, !rightProvider.isEmpty else { return false }
            if leftProvider.caseInsensitiveCompare(rightProvider) == .orderedSame { return true }
            if let options,
               let leftRow = options.providers.first(where: { $0.matches(provider: leftProvider) }),
               let rightRow = options.providers.first(where: { $0.matches(provider: rightProvider) }) {
                return leftRow.slug == rightRow.slug
            }
            return false
        }
    }

    public enum AnchorTone: Equatable, Sendable {
        case standard
        case caution
    }

    public enum AnchorIndicator: Equatable, Sendable {
        case effortGlyph
        case botFace(botName: String)
        case cautionTriangle
    }

    public struct IdleAnchor: Equatable, Sendable {
        public var activeSelection: ModelSelection?
        public var modelShortLabel: String
        public var effortLabel: String?
        public var tone: AnchorTone
        public var indicator: AnchorIndicator
        public var isInheritedBotModel: Bool
        public var isProviderUnavailable: Bool
        public var accessibilityLabel: String

        public init(
            activeSelection: ModelSelection?,
            modelShortLabel: String,
            effortLabel: String?,
            tone: AnchorTone,
            indicator: AnchorIndicator,
            isInheritedBotModel: Bool,
            isProviderUnavailable: Bool,
            accessibilityLabel: String
        ) {
            self.activeSelection = activeSelection
            self.modelShortLabel = modelShortLabel
            self.effortLabel = effortLabel
            self.tone = tone
            self.indicator = indicator
            self.isInheritedBotModel = isInheritedBotModel
            self.isProviderUnavailable = isProviderUnavailable
            self.accessibilityLabel = accessibilityLabel
        }
    }

    public struct BusyAnchor: Equatable, Sendable {
        public var selectedIntent: ComposerBusySendIntent
        public var availableIntents: [ComposerBusySendIntent]
        public var title: String
        public var symbol: String
        public var isLocked: Bool
        public var showsChevron: Bool
        public var accessibilityLabel: String

        public init(
            selectedIntent: ComposerBusySendIntent,
            availableIntents: [ComposerBusySendIntent],
            title: String,
            symbol: String,
            isLocked: Bool,
            showsChevron: Bool,
            accessibilityLabel: String
        ) {
            self.selectedIntent = selectedIntent
            self.availableIntents = availableIntents
            self.title = title
            self.symbol = symbol
            self.isLocked = isLocked
            self.showsChevron = showsChevron
            self.accessibilityLabel = accessibilityLabel
        }
    }

    public enum Mode: Equatable, Sendable {
        case idle(IdleAnchor)
        case busy(BusyAnchor)
    }

    public enum PopoverRoute: Hashable, Sendable {
        /// Opens the full `Model` picker sheet/popover (Keep List #2).
        case allModels
        /// Opens Provider Setup for the unavailable provider slug.
        case providerSetup(providerSlug: String)
    }

    public struct UnavailableProviderNotice: Equatable, Sendable {
        public var providerSlug: String
        public var providerName: String
        public var message: String
        public var actionTitle: String
        public var route: PopoverRoute

        public init(providerSlug: String, providerName: String, message: String, actionTitle: String, route: PopoverRoute) {
            self.providerSlug = providerSlug
            self.providerName = providerName
            self.message = message
            self.actionTitle = actionTitle
            self.route = route
        }
    }

    public struct FavoriteItem: Hashable, Identifiable, Sendable {
        public var selection: ModelSelection
        public var displayName: String
        public var shortName: String
        public var providerName: String
        public var contextWindowLabel: String?
        public var isSelected: Bool
        public var isAvailable: Bool

        public var id: String { "\(selection.provider)/\(selection.model)" }

        public init(
            selection: ModelSelection,
            displayName: String,
            shortName: String,
            providerName: String,
            contextWindowLabel: String?,
            isSelected: Bool,
            isAvailable: Bool
        ) {
            self.selection = selection
            self.displayName = displayName
            self.shortName = shortName
            self.providerName = providerName
            self.contextWindowLabel = contextWindowLabel
            self.isSelected = isSelected
            self.isAvailable = isAvailable
        }
    }

    public struct EffortSection: Equatable, Sendable {
        public var supportsEffort: Bool
        public var declaredEfforts: [String]?
        public var selectedEffort: ReasoningEffort?
        public var currentLabel: String
        public var currentExplanation: String
        public var stops: [ComposerEffortStop]

        public init(
            supportsEffort: Bool,
            declaredEfforts: [String]?,
            selectedEffort: ReasoningEffort?,
            currentLabel: String,
            currentExplanation: String,
            stops: [ComposerEffortStop]
        ) {
            self.supportsEffort = supportsEffort
            self.declaredEfforts = declaredEfforts
            self.selectedEffort = selectedEffort
            self.currentLabel = currentLabel
            self.currentExplanation = currentExplanation
            self.stops = stops
        }
    }

    public struct ScopeAction: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case setAsDefault
            case resetToDefault
        }

        public var kind: Kind
        public var title: String
        public var targetBotName: String?

        public init(kind: Kind, title: String, targetBotName: String? = nil) {
            self.kind = kind
            self.title = title
            self.targetBotName = targetBotName
        }
    }

    public struct ScopeFooter: Equatable, Sendable {
        public var note: String
        public var isOverridden: Bool
        /// Changes in the popover apply only to the next message, never mutating an active turn.
        public var canMutateActiveTurn: Bool
        public var setDefaultAction: ScopeAction?
        public var resetDefaultAction: ScopeAction?

        public var showsActions: Bool {
            setDefaultAction != nil || resetDefaultAction != nil
        }

        public init(
            note: String,
            isOverridden: Bool,
            canMutateActiveTurn: Bool = false,
            setDefaultAction: ScopeAction?,
            resetDefaultAction: ScopeAction?
        ) {
            self.note = note
            self.isOverridden = isOverridden
            self.canMutateActiveTurn = canMutateActiveTurn
            self.setDefaultAction = setDefaultAction
            self.resetDefaultAction = resetDefaultAction
        }
    }

    public struct PopoverState: Equatable, Sendable {
        public var activeSelection: ModelSelection?
        public var modelDisplayName: String
        public var providerMetadataLine: String
        public var contextWindowLabel: String?
        public var inheritedBotTag: String?
        public var unavailableNotice: UnavailableProviderNotice?
        public var favorites: [FavoriteItem]
        public var allModelsRoute: PopoverRoute
        public var allModelsTitle: String
        public var allModelsSheetTitle: String
        public var effortSection: EffortSection
        public var scope: ScopeFooter

        public init(
            activeSelection: ModelSelection?,
            modelDisplayName: String,
            providerMetadataLine: String,
            contextWindowLabel: String?,
            inheritedBotTag: String?,
            unavailableNotice: UnavailableProviderNotice?,
            favorites: [FavoriteItem],
            allModelsRoute: PopoverRoute = .allModels,
            allModelsTitle: String = String(localized: "All Models"),
            allModelsSheetTitle: String = String(localized: "All Models…"),
            effortSection: EffortSection,
            scope: ScopeFooter
        ) {
            self.activeSelection = activeSelection
            self.modelDisplayName = modelDisplayName
            self.providerMetadataLine = providerMetadataLine
            self.contextWindowLabel = contextWindowLabel
            self.inheritedBotTag = inheritedBotTag
            self.unavailableNotice = unavailableNotice
            self.favorites = favorites
            self.allModelsRoute = allModelsRoute
            self.allModelsTitle = allModelsTitle
            self.allModelsSheetTitle = allModelsSheetTitle
            self.effortSection = effortSection
            self.scope = scope
        }
    }

    public var mode: Mode
    /// Scoped Model & Effort popover state while idle; `nil` while the anchor is in busy intent mode.
    public var popover: PopoverState?

    public init(mode: Mode, popover: PopoverState?) {
        self.mode = mode
        self.popover = popover
    }

    public struct MeasuredContextWindow: Equatable, Sendable {
        public var tokens: Int
        public var selection: ModelSelection

        public init(tokens: Int, selection: ModelSelection) {
            self.tokens = tokens
            self.selection = selection
        }
    }

    /// Resolves the model and provider identity of a turn's reported `contextMax` so switching
    /// models (or providers that share a model ID) never carries a stale context window forward.
    /// Returns `nil` whenever the reporting model or provider identity is uncertain.
    public static func resolveMeasuredContextWindow(
        tokens: Int?,
        reportedModel: String?,
        recordedSelection: ModelSelection?,
        options: ModelOptions?
    ) -> MeasuredContextWindow? {
        guard let tokens, tokens > 0 else { return nil }
        let trimmedReported = reportedModel?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let recorded = recordedSelection {
            let recordedProvider = recorded.provider.trimmingCharacters(in: .whitespacesAndNewlines)
            if !recordedProvider.isEmpty {
                if let reported = trimmedReported, !reported.isEmpty {
                    if recorded.model == reported {
                        return MeasuredContextWindow(tokens: tokens, selection: recorded)
                    }
                } else {
                    return MeasuredContextWindow(tokens: tokens, selection: recorded)
                }
            }
        }
        guard let reported = trimmedReported, !reported.isEmpty, let options else { return nil }
        let matchingProviders = options.providers.filter { $0.models.contains(reported) }
        guard matchingProviders.count == 1, let only = matchingProviders.first, !only.slug.isEmpty else {
            return nil
        }
        return MeasuredContextWindow(
            tokens: tokens,
            selection: ModelSelection(provider: only.slug, model: reported)
        )
    }

    /// Resolves the bottom composer anchor and scoped popover from pure inputs.
    public static func resolve(_ input: Input) -> ComposerModelAnchorState {
        if input.isTurnRunning || input.isEditingQueued {
            let modes: [ComposerBusySendIntent]
            if input.isTurnRunning {
                modes = input.availableBusyIntents.isEmpty ? [.sendNext] : input.availableBusyIntents
            } else {
                modes = [.sendNext]
            }
            let selected: ComposerBusySendIntent
            if modes.contains(input.busyIntent) {
                selected = input.busyIntent
            } else if modes.contains(.steer) {
                // Matches `ConversationModel.followUpMode` and `docs/follow-ups.md` §1: unsupported
                // modes on API-only chats fall back to Steer while preserving queue-only routing.
                selected = .steer
            } else if modes.contains(.sendNext) {
                selected = .sendNext
            } else {
                selected = modes[0]
            }
            let isLocked = modes.count < 2
            let busy = BusyAnchor(
                selectedIntent: selected,
                availableIntents: modes,
                title: selected.title,
                symbol: selected.symbol,
                isLocked: isLocked,
                showsChevron: !isLocked,
                accessibilityLabel: String(localized: "Send mode: \(selected.title)")
            )
            return ComposerModelAnchorState(mode: .busy(busy), popover: nil)
        }

        let activeSelection = input.resolvedActiveModel
        let baselineSelection = input.resolvedBaselineModel
        let provider = resolveProvider(for: activeSelection, in: input.modelOptions)
        let providerName = resolveProviderName(for: activeSelection, provider: provider)
        let providerSlug = resolvedProviderIdentifier(for: activeSelection, provider: provider)

        let declaredEfforts = resolveDeclaredEfforts(for: activeSelection, provider: provider)
        let supportsReasoning = activeSelection.map { provider?.supportsReasoning($0.model) ?? true } ?? true
        let resolvedEffort: (selected: ReasoningEffort?, stops: [ComposerEffortStop])
        if supportsReasoning {
            resolvedEffort = ComposerEffortStop.resolvedStops(declared: declaredEfforts, selected: input.effectiveRequestedEffort)
        } else {
            resolvedEffort = (nil, [])
        }

        let baselineEffort = input.scope.defaultEffort?.clamped(
            to: resolveDeclaredEfforts(for: baselineSelection, in: input.modelOptions)
        )
        let modelOverridden: Bool = {
            guard let override = input.chatModelOverride else { return false }
            guard let baseline = baselineSelection else { return true }
            return !Input.sameSelection(override, baseline, in: input.modelOptions)
        }()
        let effortOverridden: Bool = supportsReasoning
            && resolvedEffort.selected != baselineEffort
            && (input.requestedEffort != nil || input.hasExplicitEffortOverride)
        let isOverridden = modelOverridden || effortOverridden

        let scopedExplicitReason: String? = {
            guard let reason = input.providerUnavailableReason else { return nil }
            guard providerMatches(
                scopedProvider: input.providerUnavailableProvider,
                activeSlug: providerSlug,
                activeProvider: provider,
                in: input.modelOptions
            ) else {
                return nil
            }
            return reason
        }()

        let unavailableNotice = resolveUnavailableNotice(
            selection: activeSelection,
            provider: provider,
            providerSlug: providerSlug,
            providerName: providerName,
            explicitReason: scopedExplicitReason
        )
        let isProviderUnavailable = unavailableNotice != nil
        let isInheritedBotModel = input.scope.botName != nil && !isOverridden && !isProviderUnavailable

        let modelDisplayName = activeSelection.map { ComposerModelNaming.displayName(for: $0.model) } ?? input.fallbackTitle
        let modelShortLabel: String
        let effortLabel: String?
        let tone: AnchorTone
        let indicator: AnchorIndicator

        if isProviderUnavailable {
            modelShortLabel = providerName.isEmpty ? (activeSelection.map { ComposerModelNaming.shortAnchorName(for: $0.model) } ?? input.fallbackTitle) : providerName
            effortLabel = String(localized: "Unavailable")
            tone = .caution
            indicator = .cautionTriangle
        } else {
            modelShortLabel = activeSelection.map { ComposerModelNaming.shortAnchorName(for: $0.model) } ?? input.fallbackTitle
            if supportsReasoning {
                effortLabel = resolvedEffort.selected.map(ComposerEffortStop.shortLabel(for:)) ?? ComposerEffortStop.autoLabel
            } else {
                effortLabel = nil
            }
            tone = .standard
            if let botName = input.scope.botName, isInheritedBotModel {
                indicator = .botFace(botName: botName)
            } else {
                indicator = .effortGlyph
            }
        }

        let accessibilityLabel: String
        if isProviderUnavailable {
            accessibilityLabel = String(localized: "\(modelShortLabel), provider unavailable")
        } else if let botName = input.scope.botName, isInheritedBotModel {
            if let effortLabel {
                accessibilityLabel = String(localized: "\(modelDisplayName), \(effortLabel) effort, \(botName)'s default")
            } else {
                accessibilityLabel = String(localized: "\(modelDisplayName), \(botName)'s default")
            }
        } else if let effortLabel {
            accessibilityLabel = String(localized: "\(modelDisplayName), \(effortLabel) effort")
        } else {
            accessibilityLabel = modelDisplayName
        }

        let idleAnchor = IdleAnchor(
            activeSelection: activeSelection,
            modelShortLabel: modelShortLabel,
            effortLabel: effortLabel,
            tone: tone,
            indicator: indicator,
            isInheritedBotModel: isInheritedBotModel,
            isProviderUnavailable: isProviderUnavailable,
            accessibilityLabel: accessibilityLabel
        )

        let scopedLiveContextTokens: Int? = {
            guard let tokens = input.activeContextWindowTokens else { return nil }
            guard let activeSelection else {
                return input.activeContextWindowSelection == nil ? tokens : nil
            }
            guard let scoped = input.activeContextWindowSelection else { return nil }
            return Input.sameSelection(scoped, activeSelection, in: input.modelOptions) ? tokens : nil
        }()

        let contextLabel = ComposerModelNaming.contextWindowLabel(for: scopedLiveContextTokens)
            ?? input.favorites.first(where: { fav in
                activeSelection.map { Input.sameSelection(fav.selection, $0, in: input.modelOptions) } ?? false
            }).flatMap { ComposerModelNaming.contextWindowLabel(for: $0.contextWindowTokens) }

        let metadataLine: String
        if isProviderUnavailable {
            let label = providerName.isEmpty ? String(localized: "Provider") : providerName
            metadataLine = String(localized: "\(label) · Provider unavailable")
        } else {
            var pieces: [String] = []
            if !providerName.isEmpty { pieces.append(providerName) }
            if let contextLabel { pieces.append(contextLabel) }
            if let botName = input.scope.botName, isInheritedBotModel {
                pieces.append(String(localized: "Inherited from \(botName)"))
            }
            metadataLine = pieces.joined(separator: " · ")
        }

        let inheritedBotTag = (isInheritedBotModel ? input.scope.botName.map { String(localized: "\($0)'s default") } : nil)

        let favorites = resolveFavorites(
            input.favorites,
            activeSelection: activeSelection,
            options: input.modelOptions,
            explicitUnavailableReason: input.providerUnavailableReason,
            explicitUnavailableProvider: input.providerUnavailableProvider
        )

        let effortSection: EffortSection
        if supportsReasoning {
            let currentLabel = resolvedEffort.selected.map(ComposerEffortStop.fullLabel(for:)) ?? ComposerEffortStop.autoLabel
            let currentExplanation = resolvedEffort.selected.map(ComposerEffortStop.explanation(for:)) ?? ComposerEffortStop.autoExplanation
            effortSection = EffortSection(
                supportsEffort: true,
                declaredEfforts: declaredEfforts,
                selectedEffort: resolvedEffort.selected,
                currentLabel: currentLabel,
                currentExplanation: currentExplanation,
                stops: resolvedEffort.stops
            )
        } else {
            effortSection = EffortSection(
                supportsEffort: false,
                declaredEfforts: declaredEfforts,
                selectedEffort: nil,
                currentLabel: ComposerEffortStop.fullLabel(for: .off),
                currentExplanation: String(localized: "This model does not support adjustable thinking effort."),
                stops: []
            )
        }

        let scopeFooter = resolveScopeFooter(scope: input.scope, isOverridden: isOverridden)

        let popover = PopoverState(
            activeSelection: activeSelection,
            modelDisplayName: modelDisplayName,
            providerMetadataLine: metadataLine,
            contextWindowLabel: contextLabel,
            inheritedBotTag: inheritedBotTag,
            unavailableNotice: unavailableNotice,
            favorites: favorites,
            effortSection: effortSection,
            scope: scopeFooter
        )

        return ComposerModelAnchorState(mode: .idle(idleAnchor), popover: popover)
    }

    // MARK: - Private resolvers

    private static func resolveProvider(for selection: ModelSelection?, in options: ModelOptions?) -> ModelProvider? {
        guard let options else { return nil }
        if let selection {
            let explicitProvider = selection.provider.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicitProvider.isEmpty {
                // Keep explicit provider identity; never substitute another provider that lists the same model.
                return options.providers.first(where: { $0.matches(provider: explicitProvider) })
            }
            if let current = options.providers.first(where: { $0.isCurrent && $0.models.contains(selection.model) }) {
                return current
            }
            return options.providers.first(where: { $0.models.contains(selection.model) })
        }
        return options.providers.first(where: \.isCurrent)
    }

    private static func resolveDeclaredEfforts(for selection: ModelSelection?, in options: ModelOptions?) -> [String]? {
        let provider = resolveProvider(for: selection, in: options)
        return resolveDeclaredEfforts(for: selection, provider: provider)
    }

    private static func resolveDeclaredEfforts(for selection: ModelSelection?, provider: ModelProvider?) -> [String]? {
        guard let selection, let provider else { return nil }
        guard let levels = provider.capabilities?[selection.model]?.reasoningEfforts, !levels.isEmpty else {
            return nil
        }
        return levels
    }

    private static func resolvedProviderIdentifier(for selection: ModelSelection?, provider: ModelProvider?) -> String {
        if let provider, !provider.slug.isEmpty { return provider.slug }
        return selection?.provider.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func providerMatches(
        scopedProvider: String?,
        activeSlug: String,
        activeProvider: ModelProvider?,
        in options: ModelOptions?
    ) -> Bool {
        let trimmedScoped = scopedProvider?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedScoped.isEmpty {
            return activeSlug.isEmpty && activeProvider == nil
        }
        if let activeProvider, activeProvider.matches(provider: trimmedScoped) {
            return true
        }
        if !activeSlug.isEmpty, activeSlug.caseInsensitiveCompare(trimmedScoped) == .orderedSame {
            return true
        }
        if let options,
           let scopedRow = options.providers.first(where: { $0.matches(provider: trimmedScoped) }),
           let activeRow = activeProvider ?? options.providers.first(where: { $0.matches(provider: activeSlug) }) {
            return scopedRow.slug == activeRow.slug
        }
        return false
    }

    private static func resolveProviderName(for selection: ModelSelection?, provider: ModelProvider?) -> String {
        if let provider, !provider.name.isEmpty { return provider.name }
        guard let raw = selection?.provider, !raw.isEmpty else { return "" }
        return ComposerModelNaming.displayName(for: raw)
    }

    private static func resolveUnavailableNotice(
        selection: ModelSelection?,
        provider: ModelProvider?,
        providerSlug: String,
        providerName: String,
        explicitReason: String?
    ) -> UnavailableProviderNotice? {
        let trimmedReason = explicitReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasExplicitReason = trimmedReason.map { !$0.isEmpty } ?? false

        let providerUnusable = provider.map { !$0.isUsable } ?? false
        let modelUnavailable = selection.flatMap { sel in provider?.isUnavailable(sel.model) } ?? false

        guard hasExplicitReason || providerUnusable || modelUnavailable else { return nil }

        let displayProvider = providerName.isEmpty ? String(localized: "This provider") : providerName
        let message: String
        if let trimmedReason, !trimmedReason.isEmpty {
            message = trimmedReason
        } else if let warning = provider?.warning?.trimmingCharacters(in: .whitespacesAndNewlines), !warning.isEmpty {
            message = warning
        } else if modelUnavailable, let selection {
            let modelName = ComposerModelNaming.displayName(for: selection.model)
            message = String(localized: "\(modelName) is unavailable on \(displayProvider). Pick another provider below or check Setup.")
        } else {
            message = String(localized: "\(displayProvider) key is missing or expired. Pick another provider below or check Setup.")
        }

        return UnavailableProviderNotice(
            providerSlug: providerSlug,
            providerName: displayProvider,
            message: message,
            actionTitle: String(localized: "Open Provider Setup…"),
            route: .providerSetup(providerSlug: providerSlug)
        )
    }

    private static func resolveFavorites(
        _ inputs: [FavoriteInput],
        activeSelection: ModelSelection?,
        options: ModelOptions?,
        explicitUnavailableReason: String?,
        explicitUnavailableProvider: String?
    ) -> [FavoriteItem] {
        let hasExplicitUnavailableReason = !(explicitUnavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        var seen: Set<String> = []
        var items: [FavoriteItem] = []
        for entry in inputs {
            let key = "\(entry.selection.provider.lowercased())/\(entry.selection.model.lowercased())"
            guard seen.insert(key).inserted else { continue }
            let provider = resolveProvider(for: entry.selection, in: options)
            let entrySlug = resolvedProviderIdentifier(for: entry.selection, provider: provider)
            let explicitlyUnavailable = hasExplicitUnavailableReason && providerMatches(
                scopedProvider: explicitUnavailableProvider,
                activeSlug: entrySlug,
                activeProvider: provider,
                in: options
            )
            let isAvailable: Bool
            if explicitlyUnavailable {
                isAvailable = false
            } else if let provider {
                isAvailable = provider.isUsable && !provider.isUnavailable(entry.selection.model)
            } else {
                isAvailable = true
            }
            let isSelected = activeSelection.map { Input.sameSelection(entry.selection, $0, in: options) } ?? false
            items.append(FavoriteItem(
                selection: entry.selection,
                displayName: ComposerModelNaming.displayName(for: entry.selection.model),
                shortName: ComposerModelNaming.shortAnchorName(for: entry.selection.model),
                providerName: resolveProviderName(for: entry.selection, provider: provider),
                contextWindowLabel: ComposerModelNaming.contextWindowLabel(for: entry.contextWindowTokens),
                isSelected: isSelected,
                isAvailable: isAvailable
            ))
        }
        return items
    }

    private static func resolveScopeFooter(scope: ScopeContext, isOverridden: Bool) -> ScopeFooter {
        switch scope {
        case .chat:
            if isOverridden {
                return ScopeFooter(
                    note: String(localized: "Override for this chat · applies to your next message."),
                    isOverridden: true,
                    setDefaultAction: ScopeAction(kind: .setAsDefault, title: String(localized: "Set as Default")),
                    resetDefaultAction: ScopeAction(kind: .resetToDefault, title: String(localized: "Reset to Default"))
                )
            }
            return ScopeFooter(
                note: String(localized: "Applies to your next message in this chat."),
                isOverridden: false,
                setDefaultAction: nil,
                resetDefaultAction: nil
            )
        case .bot(let name, _, _):
            let setAction = ScopeAction(kind: .setAsDefault, title: String(localized: "Save to \(name)"), targetBotName: name)
            let resetAction = ScopeAction(kind: .resetToDefault, title: String(localized: "Use \(name)'s Default"), targetBotName: name)
            if isOverridden {
                return ScopeFooter(
                    note: String(localized: "Override for this chat · applies to your next message."),
                    isOverridden: true,
                    setDefaultAction: setAction,
                    resetDefaultAction: resetAction
                )
            }
            return ScopeFooter(
                note: String(localized: "Using \(name)'s profile default. Changes stay in this chat."),
                isOverridden: false,
                setDefaultAction: setAction,
                resetDefaultAction: resetAction
            )
        }
    }
}
