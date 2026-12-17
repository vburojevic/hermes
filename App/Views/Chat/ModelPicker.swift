import HermesKit
import SwiftUI

/// The title of the chat: which bot and model will answer. Tapping opens the picker.
struct ModelPickerButton: View {
    @Bindable var conversation: ConversationModel
    let workspace: BotWorkspace

    @State private var isPresented = false

    /// "Claude Sonnet 4.6" (`blocks/toolbars.elyx` `modelPicker`).
    private var title: String {
        if let model = conversation.model {
            return ModelNames.display(model.model)
        }
        if let key = conversation.stableKey, let model = workspace.session(forKey: key)?.model, !model.isEmpty {
            return ModelNames.display(model)
        }
        return workspace.defaultModelName.map(ModelNames.display) ?? workspace.bot.name
    }

    var body: some View {
        Button {
            isPresented = true
        } label: {
            HStack(spacing: 7) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.tertiaryText)
            }
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model: \(title)")
        .accessibilityHint("Choose the model Hermes uses in this chat")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ModelPickerView(conversation: conversation, workspace: workspace) {
                isPresented = false
            }
            .presentationCompactAdaptation(.sheet)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .task {
            if workspace.modelOptions == nil {
                await workspace.loadModelOptions()
            }
        }
    }
}

struct ModelPickerView: View {
    @Bindable var conversation: ConversationModel
    let workspace: BotWorkspace
    let onDone: () -> Void

    @State private var query = ""
    @State private var expandedProviders: Set<String> = []

    private var providers: [ModelProvider] {
        workspace.modelOptions?.usableProviders ?? []
    }

    /// Providers Hermes reports without credentials (`authenticated: false`): shown, not hidden,
    /// with the way to give them a key (`docs/setup.md` §4.3).
    private var needingKeys: [ModelProvider] {
        workspace.modelOptions?.providers.filter { $0.authenticated == false } ?? []
    }

    @State private var addingKeyFor: ModelProvider?

    var body: some View {
        Group {
            #if os(macOS)
            macBody
            #else
            listBody
            #endif
        }
        .sheet(item: $addingKeyFor) { provider in
            ProviderKeySheet(problem: ProviderProblem(kind: .key(envVar: nil), provider: provider.slug, providerLabel: provider.name),
                             gatewayName: workspace.bot.name) { key in
                try await workspace.saveProviderKey(key, slug: provider.slug)
            }
        }
    }

    /// A provider without a key: its name, and Add Key… when Bot Mode can take one.
    private func needsKeyRow(_ provider: ModelProvider) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(provider.name).foregroundStyle(Theme.primaryText)
                Text(provider.warning ?? String(localized: "No key on \(workspace.bot.name)"))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            if workspace.roster?.isConnected == true {
                Button("Add Key…") { addingKeyFor = provider }
                    .cardButton()
                    .controlSize(.small)
            }
        }
    }

    #if os(macOS)
    /// The Mac's compact popover (`screens/mac/sheets.elyx` `macModelPicker`): search, then the
    /// models with their provider and price.
    private var macBody: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Theme.tertiaryText)
                TextField("Search models", text: $query)
                    .textFieldStyle(.plain)
            }
            .font(.callout)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(8)
            ScrollView {
                VStack(spacing: 2) {
                    macRow(title: String(localized: "Gateway default"), subtitle: workspace.defaultModelName, isSelected: conversation.model == nil) {
                        select(nil)
                    }
                    ForEach(providers) { provider in
                        let models = visibleModels(for: provider)
                        if !models.isEmpty {
                            Divider().padding(.vertical, 4)
                            ForEach(models, id: \.self) { model in
                                macRow(
                                    title: ModelNames.display(model),
                                    subtitle: [provider.name, provider.isCurrent && model == workspace.modelOptions?.model ? String(localized: "Default") : nil, provider.pricing?[model].flatMap(shortPrice)].compactMap { $0 }.joined(separator: " · "),
                                    isSelected: conversation.model == ModelSelection(provider: provider.slug, model: model),
                                    isDisabled: provider.isUnavailable(model)
                                ) {
                                    select(ModelSelection(provider: provider.slug, model: model))
                                }
                            }
                            if query.isEmpty && provider.models.count > models.count {
                                Button("Show all \(provider.models.count)") { expandedProviders.insert(provider.slug) }
                                    .buttonStyle(.plain)
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                            }
                        }
                    }
                    if !needingKeys.isEmpty {
                        // The iPhone list's header and footer, so the Mac says why too
                        // (`docs/errors.md` §8.6 model.needsKey).
                        Divider().padding(.vertical, 4)
                        Text("Needs a key")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(needingKeys) { provider in
                            needsKeyRow(provider)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                        }
                        Text("Hermes on \(workspace.bot.name) has no key for these. Or add one there with `hermes model`.")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                    }
                    if workspace.modelOptions == nil, let error = workspace.modelOptionsError {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(optionsProblem(error)).font(.caption).foregroundStyle(Theme.secondaryText)
                            Button("Try Again") { Task { await workspace.loadModelOptions(refresh: true) } }
                                .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                    } else if workspace.modelOptions == nil {
                        SkeletonRows(count: 3).padding(10)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
            Divider()
            HStack {
                Text(providers.isEmpty ? String(localized: "No other models on this gateway") : String(localized: "\(providers.reduce(0) { $0 + $1.models.count }) models"))
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                Spacer()
                Button {
                    Task { await workspace.loadModelOptions(refresh: true) }
                } label: {
                    if workspace.isRefreshingModels {
                        Spinner(size: .mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.secondaryText)
                .help("Refresh models from all providers")
                .disabled(workspace.isRefreshingModels)
            }
            .padding(.horizontal, 12)
            .frame(height: 30)
        }
        .frame(width: 300, height: 380)
    }

    private func macRow(title: String, subtitle: String?, isSelected: Bool, isDisabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.bold))
                    .opacity(isSelected ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout)
                        .foregroundStyle(isDisabled ? Theme.tertiaryText : Theme.primaryText)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(isSelected ? Theme.rowSelected : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func shortPrice(_ pricing: ModelProvider.Pricing) -> String? {
        if pricing.free == true { return String(localized: "Free") }
        guard let input = pricing.input, let output = pricing.output else { return nil }
        return "\(input) / \(output)"
    }
    #endif

    private var listBody: some View {
        NavigationStack {
            List {
                Section {
                    row(
                        title: String(localized: "Gateway default"),
                        subtitle: workspace.defaultModelName,
                        isSelected: conversation.model == nil
                    ) {
                        select(nil)
                    }
                }
                ForEach(providers) { provider in
                    let models = visibleModels(for: provider)
                    if !models.isEmpty {
                        Section {
                            ForEach(models, id: \.self) { model in
                                row(
                                    title: ModelNames.display(model),
                                    subtitle: model.contains("/") ? model : provider.pricing?[model].flatMap(priceLabel),
                                    isSelected: conversation.model == ModelSelection(provider: provider.slug, model: model),
                                    isDisabled: provider.isUnavailable(model)
                                ) {
                                    select(ModelSelection(provider: provider.slug, model: model))
                                }
                            }
                            if query.isEmpty && provider.models.count > models.count {
                                Button("Show all \(provider.models.count)") {
                                    expandedProviders.insert(provider.slug)
                                }
                                .font(.footnote.weight(.medium))
                            }
                        } header: {
                            HStack {
                                Text(provider.name)
                                if provider.isCurrent {
                                    Text("Default")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Theme.surfaceRaised, in: Capsule())
                                }
                            }
                        } footer: {
                            if let warning = provider.warning {
                                Text(warning)
                            }
                        }
                    }
                }
                if !needingKeys.isEmpty {
                    Section {
                        ForEach(needingKeys) { provider in
                            needsKeyRow(provider)
                        }
                    } header: {
                        Text("Needs a key")
                    } footer: {
                        Text("Hermes on \(workspace.bot.name) has no key for these. Or add one there with `hermes model`.")
                    }
                }
                if workspace.modelOptions == nil, let error = workspace.modelOptionsError {
                    Section {
                        Text(optionsProblem(error)).foregroundStyle(Theme.secondaryText)
                        Button("Try Again") { Task { await workspace.loadModelOptions(refresh: true) } }
                    }
                } else if workspace.modelOptions == nil {
                    Section { SkeletonRows(count: 3) }
                } else if providers.isEmpty {
                    Section {
                        Text("Hermes didn't report any other models. Configure providers with `hermes model` on the gateway.")
                            .font(.footnote)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #else
            .listStyle(.insetGrouped)
            #endif
            .searchable(text: $query, prompt: "Search models")
            .navigationTitle("Model")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
                ToolbarItem(placement: Self.refreshPlacement) {
                    Button {
                        Task { await workspace.loadModelOptions(refresh: true) }
                    } label: {
                        if workspace.isRefreshingModels {
                            Spinner()
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .help("Refresh models from all providers")
                    .accessibilityLabel("Refresh models")
                    .disabled(workspace.isRefreshingModels)
                }
            }
            // The design gives Refresh no title for the iPhone Duo's vertical bar, so the picker
            // keeps its horizontal bar there (`docs/design-to-swiftui.md` §5).
            .keepsHorizontalBar()
        }
        #if os(macOS)
        .frame(width: 380, height: 520)
        #endif
    }

    private static var refreshPlacement: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .automatic
        #endif
    }

    private func visibleModels(for provider: ModelProvider) -> [String] {
        if !query.isEmpty {
            return provider.models.filter {
                $0.localizedCaseInsensitiveContains(query) || provider.name.localizedCaseInsensitiveContains(query)
            }
        }
        if expandedProviders.contains(provider.slug) {
            return provider.models
        }
        let featured = (provider.featuredModels ?? []).filter(provider.models.contains)
        var shortlist = featured.isEmpty ? Array(provider.models.prefix(6)) : featured
        if let selected = conversation.model, selected.provider == provider.slug, !shortlist.contains(selected.model) {
            shortlist.insert(selected.model, at: 0)
        }
        return shortlist
    }

    private func priceLabel(_ pricing: ModelProvider.Pricing) -> String? {
        if pricing.free == true { return String(localized: "Free") }
        guard let input = pricing.input, let output = pricing.output else { return nil }
        return String(localized: "\(input) in · \(output) out per 1M")
    }

    /// "Couldn't load the models. <the cause in short>" (`docs/errors.md` §8.6 model.options, §7.2).
    private func optionsProblem(_ error: any Error) -> String {
        ProblemRow.text(.modelOptionsFailed(cause: conversation.problem(error)))
    }

    private func select(_ selection: ModelSelection?) {
        conversation.pickModel(selection)
        onDone()
    }

    private func row(title: String, subtitle: String?, isSelected: Bool, isDisabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(isDisabled ? Theme.tertiaryText : Theme.primaryText)
                    if let subtitle, subtitle != title {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.tertiaryText)
                            .lineLimit(1)
                    }
                }
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Wave 1A · Bottom composer model & effort anchor

/// Local per-Bot default reasoning effort saved when the person taps "Save to <Bot>"
/// (`docs/polish-wave1.md` §1A). The Bot's default model lives on its Hermes profile via
/// `profiles.configure`; reasoning effort has no profile field in Hermes yet.
enum BotModelDefaults {
    private static func effortKey(gateway: UUID, bot: String) -> String { "botEffort.\(gateway.uuidString).\(bot)" }

    static func effort(gateway: UUID, bot: String) -> ReasoningEffort? {
        UserDefaults.standard.string(forKey: effortKey(gateway: gateway, bot: bot)).flatMap(ReasoningEffort.init(rawValue:))
    }

    static func saveEffort(_ effort: ReasoningEffort?, gateway: UUID, bot: String) {
        let defaults = UserDefaults.standard
        if let effort {
            defaults.set(effort.rawValue, forKey: effortKey(gateway: gateway, bot: bot))
        } else {
            defaults.removeObject(forKey: effortKey(gateway: gateway, bot: bot))
        }
    }
}

/// Resolves the pure `ComposerModelAnchorState` from a chat and its workspace (`docs/polish-wave1.md` §1A).
@MainActor
enum ComposerModelAnchorResolver {
    struct Resolved {
        var input: ComposerModelAnchorState.Input
        var state: ComposerModelAnchorState
        var botAppearance: BotAppearance?
    }

    static func resolve(
        conversation: ConversationModel,
        workspace: BotWorkspace,
        hasExplicitEffortOverride: Bool,
        isTurnRunning: Bool,
        providerUnavailableReason: String? = nil,
        providerUnavailableProvider: String? = nil
    ) -> Resolved {
        let options = workspace.modelOptions
        let gatewayOptionDefault = workspace.gatewayDefaultModel

        let scope: ComposerModelAnchorState.ScopeContext
        let botAppearance: BotAppearance?
        if conversation.isBotChat,
           let roster = workspace.roster,
           let botName = conversation.botName,
           let bot = roster.bot(named: botName) {
            let profileModel: ModelSelection? = bot.model.flatMap { model in
                model.isEmpty ? nil : ModelSelection(provider: bot.provider ?? "", model: model)
            }
            let botDefaultModel = profileModel ?? gatewayOptionDefault
            let botDefaultEffort = BotModelDefaults.effort(gateway: workspace.bot.id, bot: botName)
            scope = .bot(name: bot.title, defaultModel: botDefaultModel, defaultEffort: botDefaultEffort)
            botAppearance = roster.appearance(for: bot)
        } else {
            let baselineModel = workspace.preferredModel ?? gatewayOptionDefault
            scope = .chat(gatewayDefault: baselineModel, defaultEffort: workspace.preferredEffort)
            botAppearance = nil
        }

        let chatModelOverride: ModelSelection? = {
            if let picked = conversation.model { return picked }
            if !conversation.isBotChat, workspace.preferredModel != nil {
                return gatewayOptionDefault
            }
            if let key = conversation.stableKey,
               let sessionModel = workspace.session(forKey: key)?.model,
               !sessionModel.isEmpty,
               !conversation.isBotChat {
                let matching = options?.providers.filter { $0.models.contains(sessionModel) } ?? []
                let sessionProvider = matching.count == 1 ? matching[0].slug : (options?.provider ?? "")
                return ModelSelection(provider: sessionProvider, model: sessionModel)
            }
            return nil
        }()

        let activeModelForContext: ModelSelection? = chatModelOverride ?? scope.defaultModel ?? gatewayOptionDefault
        let measuredContext = latestContextWindow(in: conversation, options: options)
        let favorites = buildFavorites(
            options: options,
            active: activeModelForContext,
            measuredContext: measuredContext
        )

        let availableBusy: [ComposerBusySendIntent] = (conversation.isWorking && !conversation.canQueue
            ? conversation.availableFollowUpModes
            : [.sendNext]).map(\.busySendIntent)

        let explicitEffort = hasExplicitEffortOverride || (conversation.reasoningEffort != scope.defaultEffort)

        let input = ComposerModelAnchorState.Input(
            isTurnRunning: isTurnRunning,
            isEditingQueued: conversation.editingQueued != nil,
            busyIntent: conversation.followUpMode.busySendIntent,
            availableBusyIntents: availableBusy,
            chatModelOverride: chatModelOverride,
            requestedEffort: conversation.reasoningEffort,
            hasExplicitEffortOverride: explicitEffort,
            scope: scope,
            modelOptions: options,
            favorites: favorites,
            activeContextWindowTokens: measuredContext?.tokens,
            activeContextWindowSelection: measuredContext?.selection,
            providerUnavailableReason: providerUnavailableReason,
            providerUnavailableProvider: providerUnavailableProvider,
            fallbackTitle: workspace.bot.name
        )

        return Resolved(
            input: input,
            state: ComposerModelAnchorState.resolve(input),
            botAppearance: botAppearance
        )
    }

    private static func latestContextWindow(
        in conversation: ConversationModel,
        options: ModelOptions?
    ) -> ComposerModelAnchorState.MeasuredContextWindow? {
        for item in conversation.items.reversed() {
            if case .assistant(let turn) = item, let maxTokens = turn.usage?.contextMax, maxTokens > 0 {
                return ComposerModelAnchorState.resolveMeasuredContextWindow(
                    tokens: maxTokens,
                    reportedModel: turn.usage?.model,
                    recordedSelection: conversation.lastTurnModelSelection,
                    options: options
                )
            }
        }
        return nil
    }

    private static func buildFavorites(
        options: ModelOptions?,
        active: ModelSelection?,
        measuredContext: ComposerModelAnchorState.MeasuredContextWindow?
    ) -> [ComposerModelAnchorState.FavoriteInput] {
        guard let options else {
            if let active {
                let tokens: Int? = if let measured = measuredContext,
                                      measured.selection.model == active.model,
                                      !measured.selection.provider.isEmpty,
                                      measured.selection.provider.caseInsensitiveCompare(active.provider) == .orderedSame {
                    measured.tokens
                } else {
                    nil
                }
                return [ComposerModelAnchorState.FavoriteInput(
                    selection: active,
                    contextWindowTokens: tokens
                )]
            }
            return []
        }

        var result: [ComposerModelAnchorState.FavoriteInput] = []
        var seen: Set<String> = []

        func append(_ selection: ModelSelection) {
            let key = "\(selection.provider.lowercased())/\(selection.model.lowercased())"
            guard seen.insert(key).inserted else { return }
            let tokens: Int? = if let measured = measuredContext,
                                  measured.selection.model == selection.model,
                                  !measured.selection.provider.isEmpty,
                                  !selection.provider.isEmpty,
                                  measured.selection.provider.caseInsensitiveCompare(selection.provider) == .orderedSame {
                measured.tokens
            } else {
                nil
            }
            result.append(ComposerModelAnchorState.FavoriteInput(selection: selection, contextWindowTokens: tokens))
        }

        let orderedProviders = options.usableProviders.sorted { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            return false
        }

        for provider in orderedProviders {
            var shortlist = (provider.featuredModels ?? []).filter { provider.models.contains($0) && !provider.isUnavailable($0) }
            if shortlist.isEmpty {
                shortlist = Array(provider.models.filter { !provider.isUnavailable($0) }.prefix(3))
            }
            // Keep Claude Opus right beside Sonnet when the provider exposes both so switching is one tap.
            if let opus = provider.models.first(where: { $0.localizedCaseInsensitiveContains("claude-opus") && !provider.isUnavailable($0) }),
               !shortlist.contains(opus) {
                let insertAt = min(1, shortlist.count)
                shortlist.insert(opus, at: insertAt)
            }
            for model in shortlist where result.count < 3 {
                append(ModelSelection(provider: provider.slug, model: model))
            }
        }

        if let active, !active.model.isEmpty {
            let alreadyPresent = result.contains {
                $0.selection.model == active.model
                    && ($0.selection.provider.isEmpty || active.provider.isEmpty
                        || $0.selection.provider.caseInsensitiveCompare(active.provider) == .orderedSame)
            }
            if !alreadyPresent {
                let providerSlug = active.provider.isEmpty
                    ? (options.providers.first(where: { $0.models.contains(active.model) })?.slug ?? options.provider ?? "")
                    : active.provider
                append(ModelSelection(provider: providerSlug, model: active.model))
            }
        }

        return result
    }
}

/// The bottom composer idle Model & Effort anchor (`blocks/polish-composer.elyx` `modelEffortAnchor*`):
/// 36 pt visual pill inside a 44 pt hit target (44 pt tall in AX5 `chipRow`).
struct ModelEffortAnchorPill: View {
    let anchor: ComposerModelAnchorState.IdleAnchor
    var botAppearance: BotAppearance?
    var isOpen: Bool
    var showsReduceMotionOutline: Bool
    let action: () -> Void

    @Environment(\.composerChipSizing) private var composerSizing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var pillHeight: CGFloat {
        max(36, composerSizing?.chipMinHeight ?? 36)
    }

    private var verticalHitMargin: CGFloat {
        max(ComposerSizing.minimumHitTarget - pillHeight, 0) / 2
    }

    private var isAccessibilitySize: Bool {
        composerSizing?.isAccessibilitySize == true
    }

    private var usesInkFill: Bool {
        isOpen && !reduceMotion && anchor.tone != .caution
    }

    private var usesReduceMotionBorder: Bool {
        reduceMotion && (isOpen || showsReduceMotionOutline) && anchor.tone != .caution
    }

    private var fillColor: Color {
        if anchor.tone == .caution { return Theme.cautionTint }
        if usesInkFill { return Theme.ink }
        return Theme.surfaceRaised
    }

    private var borderColor: Color? {
        if anchor.tone == .caution { return Theme.caution }
        if usesInkFill { return nil }
        if usesReduceMotionBorder { return Theme.ink }
        return Theme.hairline
    }

    private var borderWidth: CGFloat {
        usesReduceMotionBorder ? 1.5 : 0.5
    }

    private var primaryColor: Color {
        usesInkFill ? Theme.inkForeground : Theme.primaryText
    }

    private var secondaryColor: Color {
        if anchor.tone == .caution { return Theme.caution }
        return usesInkFill ? Theme.inkForegroundSecondary : Theme.secondaryText
    }

    private var tertiaryColor: Color {
        usesInkFill ? Theme.inkForegroundSecondary : Theme.tertiaryText
    }

    private var viewerSymbol: String {
        switch anchor.indicator {
        case .cautionTriangle: "exclamationmark.triangle"
        case .effortGlyph, .botFace: "lightbulb"
        }
    }

    private var viewerTitle: String {
        if let effort = anchor.effortLabel {
            return "\(anchor.modelShortLabel) · \(effort)"
        }
        return anchor.modelShortLabel
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: isAccessibilitySize ? 6 : 4) {
                leadingIndicator
                    .fixedSize()
                Text(anchor.modelShortLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let effort = anchor.effortLabel {
                    Text("·")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(tertiaryColor)
                        .fixedSize()
                        .accessibilityHidden(true)
                    Text(effort)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                        .fixedSize(horizontal: anchor.tone != .caution, vertical: false)
                        .layoutPriority(0.8)
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: composerSizing?.chipChevronSize ?? 10, weight: .semibold))
                    .foregroundStyle(tertiaryColor)
                    .fixedSize()
            }
            .animation(reduceMotion ? nil : Theme.gentle, value: viewerTitle)
            .padding(.leading, isAccessibilitySize ? 14 : 9)
            .padding(.trailing, isAccessibilitySize ? 14 : 8)
            .frame(height: pillHeight)
            .background(Capsule().fill(fillColor))
            .overlay {
                if let borderColor {
                    Capsule().strokeBorder(borderColor, lineWidth: borderWidth)
                }
            }
            .padding(.vertical, verticalHitMargin)
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .padding(.vertical, -verticalHitMargin)
        .accessibilityIdentifier("composer.modelEffortAnchor")
        .accessibilityLabel(anchor.accessibilityLabel)
        .accessibilityHint(String(localized: "Choose model and thinking effort for your next message"))
        .accessibilityShowsLargeContentViewer {
            Label(viewerTitle, systemImage: viewerSymbol)
        }
        .help(anchor.accessibilityLabel)
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch anchor.indicator {
        case .effortGlyph:
            Image(systemName: "lightbulb")
                .font(.system(size: composerSizing?.chipGlyph(13) ?? 13, weight: .medium))
                .foregroundStyle(usesInkFill ? Theme.inkForeground : Theme.secondaryText)
        case .botFace:
            if let botAppearance {
                BotFace(appearance: botAppearance, size: isAccessibilitySize ? 20 : 16)
            } else {
                Image(systemName: "lightbulb")
                    .font(.system(size: composerSizing?.chipGlyph(13) ?? 13, weight: .medium))
                    .foregroundStyle(usesInkFill ? Theme.inkForeground : Theme.secondaryText)
            }
        case .cautionTriangle:
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: composerSizing?.chipGlyph(13) ?? 13, weight: .semibold))
                .foregroundStyle(Theme.caution)
        }
    }
}

/// Scoped Liquid Glass Model & Effort popover anchored directly above the bottom composer pill
/// (`blocks/polish-composer.elyx` `modelEffortPopover*`). Never stacks glass on glass: internal
/// buttons use opaque `ink`, `surface`, and `.cardButton()` fills.
struct ModelEffortPopoverView: View {
    let popover: ComposerModelAnchorState.PopoverState
    var botAppearance: BotAppearance?
    var width: CGFloat
    var composerTop: ComposerTop?
    var spacing: CGFloat = 8
    let onSelectModel: (ModelSelection) -> Void
    let onSelectEffort: (ReasoningEffort?) -> Void
    let onSetAsDefault: () -> Void
    let onResetToDefault: () -> Void
    let onAllModels: () -> Void
    let onProviderSetup: (String) -> Void

    @Environment(\.composerCeiling) private var ceiling
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    #if os(macOS)
    private static let cornerRadius: CGFloat = 16
    #else
    private static let cornerRadius: CGFloat = 22
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let notice = popover.unavailableNotice {
                    unavailableBanner(notice)
                }
                favoritesSection
                divider
                effortSection
                divider
                scopeFooter
            }
            .padding(14)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: width)
        .frame(maxHeight: ComposerMenuRoom.height(ceiling: ceiling, panelTop: composerTop?.y, spacing: spacing))
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: .rect(cornerRadius: Self.cornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(localized: "Model and thinking effort"))
        .accessibilityIdentifier("composer.modelEffortPopover")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(popover.modelDisplayName)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .lineLimit(1)
                if !popover.providerMetadataLine.isEmpty {
                    Text(popover.providerMetadataLine)
                        .font(.footnote)
                        .foregroundStyle(popover.unavailableNotice != nil ? Theme.caution : Theme.secondaryText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let tag = popover.inheritedBotTag, let botAppearance {
                HStack(spacing: 5) {
                    BotFace(appearance: botAppearance, size: 15)
                    Text(tag)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                .padding(.leading, 6)
                .padding(.trailing, 8)
                .frame(height: 26)
                .background(Theme.surface, in: Capsule())
            }
        }
    }

    private func unavailableBanner(_ notice: ComposerModelAnchorState.UnavailableProviderNotice) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.caution)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.message)
                    .font(.footnote)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button(notice.actionTitle) {
                    onProviderSetup(notice.providerSlug)
                }
                .buttonStyle(.plain)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.link)
                .accessibilityIdentifier("composer.modelPopover.providerSetup")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(Theme.cautionTint, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.caution, lineWidth: 0.5)
        }
    }

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Favorites")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.tertiaryText)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(popover.favorites) { fav in
                        Button {
                            onSelectModel(fav.selection)
                        } label: {
                            Text(fav.shortName)
                                .font(.footnote.weight(fav.isSelected ? .semibold : .medium))
                                .foregroundStyle(fav.isSelected ? Theme.inkForeground : Theme.primaryText)
                                .lineLimit(1)
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(fav.isSelected ? Theme.ink : Theme.surface, in: Capsule())
                                .overlay {
                                    if !fav.isSelected {
                                        Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5)
                                    }
                                }
                                .opacity(fav.isAvailable ? 1 : 0.5)
                        }
                        .buttonStyle(PressableStyle())
                        .disabled(!fav.isAvailable)
                        .accessibilityAddTraits(fav.isSelected ? .isSelected : [])
                        .accessibilityLabel(fav.displayName)
                    }
                    Button(action: onAllModels) {
                        HStack(spacing: 4) {
                            Text(popover.allModelsTitle)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(1)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(Theme.tertiaryText)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 32)
                        .background(Theme.surface, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityIdentifier("composer.modelPopover.allModels")
                }
            }
        }
    }

    private var effortSection: some View {
        let effort = popover.effortSection
        let isAutoSelected = effort.selectedEffort == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Thinking effort")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                if effort.supportsEffort {
                    if !isAutoSelected {
                        Text(effort.currentLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .animation(reduceMotion ? nil : Theme.gentle, value: effort.currentLabel)
                    }
                    Button {
                        onSelectEffort(nil)
                    } label: {
                        Text(ComposerEffortStop.autoLabel)
                            .font(.caption.weight(isAutoSelected ? .semibold : .medium))
                            .foregroundStyle(isAutoSelected ? Theme.inkForeground : Theme.secondaryText)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 26)
                            .background(
                                isAutoSelected ? Theme.ink : Theme.controlFill,
                                in: Capsule()
                            )
                            .padding(.vertical, 9)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    .padding(.vertical, -9)
                    .accessibilityLabel(ComposerEffortStop.autoLabel)
                    .accessibilityHint(ComposerEffortStop.autoExplanation)
                    .accessibilityAddTraits(isAutoSelected ? .isSelected : [])
                    .accessibilityIdentifier("composer.effortStop.auto")
                } else {
                    Text(effort.currentLabel)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                }
            }
            if effort.supportsEffort, !effort.stops.isEmpty {
                HStack(spacing: 4) {
                    ForEach(effort.stops) { stop in
                        Button {
                            onSelectEffort(stop.level)
                        } label: {
                            Text(trackLabel(for: stop, totalCount: effort.stops.count))
                                .font(.caption.weight(stop.isSelected ? .semibold : .medium))
                                .foregroundStyle(stop.isSelected ? Theme.inkForeground : Theme.secondaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background(
                                    stop.isSelected ? Theme.ink : .clear,
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(stop.fullLabel)
                        .accessibilityHint(stop.explanation)
                        .accessibilityAddTraits(stop.isSelected ? .isSelected : [])
                        .accessibilityIdentifier("composer.effortStop.\(stop.level.rawValue)")
                    }
                }
                .padding(3)
                .background(Theme.controlFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            Text(effort.currentExplanation)
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .animation(reduceMotion ? nil : Theme.gentle, value: effort.currentExplanation)
        }
    }

    private func trackLabel(for stop: ComposerEffortStop, totalCount: Int) -> String {
        if stop.level == .xhigh, totalCount > 5 {
            return String(localized: "XHigh")
        }
        return stop.shortLabel
    }

    private var scopeFooter: some View {
        let scope = popover.scope
        return VStack(alignment: .leading, spacing: 8) {
            Text(scope.note)
                .font(.caption)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            if scope.showsActions {
                HStack(spacing: 8) {
                    if let setAction = scope.setDefaultAction {
                        Button(action: onSetAsDefault) {
                            Text(setAction.title)
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                        }
                        .cardButton()
                        .controlSize(.small)
                        .accessibilityIdentifier("composer.modelPopover.setDefault")
                    }
                    if let resetAction = scope.resetDefaultAction {
                        Button(action: onResetToDefault) {
                            Text(resetAction.title)
                                .font(.footnote.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .frame(height: 24)
                        }
                        .cardButton()
                        .controlSize(.small)
                        .accessibilityIdentifier("composer.modelPopover.resetDefault")
                    }
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Theme.separator)
            .frame(height: 1)
    }
}

/// AX5 rounded sheet for Model & Effort (`screens/iphone/polish-composer-anchor-ax5.elyx`
/// `iphoneAnchorSheetAx5`): stacked favorites and vertical discrete effort stops with full wrapped
/// explanations so nothing truncates at accessibility text sizes.
struct ModelEffortAX5SheetView: View {
    let popover: ComposerModelAnchorState.PopoverState
    var botAppearance: BotAppearance?
    let onSelectModel: (ModelSelection) -> Void
    let onSelectEffort: (ReasoningEffort?) -> Void
    let onSetAsDefault: () -> Void
    let onResetToDefault: () -> Void
    let onAllModels: () -> Void
    let onProviderSetup: (String) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(popover.modelDisplayName)
                        .font(.title2.bold())
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if !popover.providerMetadataLine.isEmpty {
                        Text(popover.providerMetadataLine)
                            .font(.footnote)
                            .foregroundStyle(popover.unavailableNotice != nil ? Theme.caution : Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let tag = popover.inheritedBotTag, let botAppearance {
                        HStack(spacing: 6) {
                            BotFace(appearance: botAppearance, size: 18)
                            Text(tag)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Theme.secondaryText)
                        }
                        .padding(.top, 4)
                    }
                }

                if let notice = popover.unavailableNotice {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(notice.message, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(Theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button(notice.actionTitle) {
                            onProviderSetup(notice.providerSlug)
                        }
                        .buttonStyle(.plain)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.link)
                        .frame(minHeight: 44, alignment: .leading)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.cautionTint, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(Theme.caution, lineWidth: 0.5)
                    }
                }

                if !popover.favorites.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Favorites")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                        ForEach(Array(popover.favorites.enumerated()), id: \.element.id) { index, fav in
                            if index > 0 {
                                Rectangle().fill(Theme.separator).frame(height: 1)
                            }
                            Button {
                                onSelectModel(fav.selection)
                            } label: {
                                HStack(spacing: 10) {
                                    Text(fav.displayName)
                                        .font(.body.weight(fav.isSelected ? .semibold : .regular))
                                        .foregroundStyle(Theme.primaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if fav.isSelected {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(Theme.ink)
                                    }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!fav.isAvailable)
                            .opacity(fav.isAvailable ? 1 : 0.5)
                            .accessibilityAddTraits(fav.isSelected ? .isSelected : [])
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                if popover.effortSection.supportsEffort, !popover.effortSection.stops.isEmpty {
                    let isAutoSelected = popover.effortSection.selectedEffort == nil
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Thinking effort")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.tertiaryText)
                        Button {
                            onSelectEffort(nil)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(ComposerEffortStop.autoLabel)
                                        .font(.body.weight(isAutoSelected ? .semibold : .regular))
                                        .foregroundStyle(Theme.primaryText)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    if isAutoSelected {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(Theme.ink)
                                    }
                                }
                                Text(ComposerEffortStop.autoExplanation)
                                    .font(.footnote)
                                    .foregroundStyle(Theme.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isAutoSelected ? .isSelected : [])
                        .accessibilityIdentifier("composer.effortStop.auto")
                        ForEach(Array(popover.effortSection.stops.enumerated()), id: \.element.id) { _, stop in
                            Rectangle().fill(Theme.separator).frame(height: 1)
                            Button {
                                onSelectEffort(stop.level)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(stop.fullLabel)
                                            .font(.body.weight(stop.isSelected ? .semibold : .regular))
                                            .foregroundStyle(Theme.primaryText)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        if stop.isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(Theme.ink)
                                        }
                                    }
                                    Text(stop.explanation)
                                        .font(.footnote)
                                        .foregroundStyle(Theme.secondaryText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(stop.isSelected ? .isSelected : [])
                            .accessibilityIdentifier("composer.effortStop.\(stop.level.rawValue)")
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.sheetCell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text(popover.scope.note)
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if popover.scope.showsActions {
                        if let setAction = popover.scope.setDefaultAction {
                            Button(action: onSetAsDefault) {
                                Text(setAction.title)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .cardButton()
                        }
                        if let resetAction = popover.scope.resetDefaultAction {
                            Button(action: onResetToDefault) {
                                Text(resetAction.title)
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .cardButton()
                        }
                    }
                }

                Button(action: onAllModels) {
                    Text(popover.allModelsSheetTitle)
                        .font(.headline)
                        .foregroundStyle(Theme.inkForeground)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 18)
                        .background(Theme.ink, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(PressableStyle())
                .accessibilityIdentifier("composer.modelPopover.allModels")

                Button("Done", action: onDismiss)
                    .font(.body.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 32)
        }
        .background(Theme.sheetBackground)
        .presentationDragIndicator(.visible)
        .accessibilityIdentifier("composer.modelEffortSheetAx5")
    }
}
