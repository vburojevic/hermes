import Foundation
import Testing
@testable import HermesKit

@Suite("Composer model-effort anchor and skill tray insertion")
struct ComposerAnchorAndSkillTrayTests {
    // MARK: - Fixtures

    private static let sonnet = ModelSelection(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")
    private static let opus = ModelSelection(provider: "anthropic", model: "anthropic/claude-opus-4.6")
    private static let openRouterOpus = ModelSelection(provider: "openrouter", model: "anthropic/claude-opus-4.6")
    private static let haiku = ModelSelection(provider: "anthropic", model: "anthropic/claude-haiku-4.5")
    private static let plainChat = ModelSelection(provider: "openai", model: "gpt-4o-mini")

    private static func makeModelOptions(
        openRouterAuthenticated: Bool = true,
        anthropicAuthenticated: Bool = true,
        unavailableModels: [String] = []
    ) -> ModelOptions {
        var openRouter = ModelProvider(
            slug: "openrouter",
            name: "OpenRouter",
            isCurrent: true,
            models: [sonnet.model, opus.model],
            authenticated: openRouterAuthenticated
        )
        openRouter.capabilities = [
            sonnet.model: .init(fast: false, reasoning: true, canDisableReasoning: true, reasoningEfforts: ["low", "medium", "high", "max"]),
            opus.model: .init(fast: false, reasoning: true, canDisableReasoning: true, reasoningEfforts: ["low", "medium", "high", "xhigh", "max"]),
        ]
        openRouter.unavailableModels = unavailableModels

        var anthropic = ModelProvider(
            slug: "anthropic",
            name: "Anthropic",
            isCurrent: false,
            models: [opus.model, haiku.model],
            authenticated: anthropicAuthenticated
        )
        anthropic.capabilities = [
            opus.model: .init(fast: false, reasoning: true, canDisableReasoning: true, reasoningEfforts: ["low", "medium", "high", "max"]),
            haiku.model: .init(fast: true, reasoning: true, canDisableReasoning: true, reasoningEfforts: ["low", "medium"]),
        ]

        var openai = ModelProvider(
            slug: "openai",
            name: "OpenAI",
            isCurrent: false,
            models: [plainChat.model],
            authenticated: true
        )
        openai.capabilities = [
            plainChat.model: .init(fast: true, reasoning: false, canDisableReasoning: true, reasoningEfforts: nil),
        ]

        return ModelOptions(
            providers: [openRouter, anthropic, openai],
            model: sonnet.model,
            provider: openRouter.slug
        )
    }

    private static let favorites: [ComposerModelAnchorState.FavoriteInput] = [
        .init(selection: sonnet, contextWindowTokens: 200_000),
        .init(selection: opus, contextWindowTokens: 1_000_000),
    ]

    // MARK: - Wave 1A: Idle vs busy anchor switching

    @Test func idleAnchorShowsActiveShortModelAndEffortWithScopedPopover() throws {
        let input = ComposerModelAnchorState.Input(
            isTurnRunning: false,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(),
            favorites: Self.favorites + [Self.favorites[0]],
            activeContextWindowTokens: 200_000
        )

        let state = ComposerModelAnchorState.resolve(input)
        guard case .idle(let anchor) = state.mode else {
            Issue.record("Expected idle mode when no turn is running")
            return
        }
        #expect(anchor.modelShortLabel == "Sonnet 4.6")
        #expect(anchor.effortLabel == "Med")
        #expect(anchor.tone == .standard)
        #expect(anchor.indicator == .effortGlyph)
        #expect(!anchor.isInheritedBotModel)
        #expect(!anchor.isProviderUnavailable)

        let popover = try #require(state.popover)
        #expect(popover.modelDisplayName == "Claude Sonnet 4.6")
        #expect(popover.providerMetadataLine == "OpenRouter · 200K context")
        #expect(popover.allModelsRoute == .allModels)
        #expect(popover.allModelsTitle == "All Models")
        #expect(popover.allModelsSheetTitle == "All Models…")
        #expect(popover.favorites.map(\.shortName) == ["Sonnet 4.6", "Opus 4.6"])
        #expect(popover.favorites.first?.isSelected == true)
        #expect(popover.favorites.last?.isSelected == false)
        #expect(popover.scope.isOverridden == false)
        #expect(popover.scope.showsActions == false)
        #expect(popover.scope.canMutateActiveTurn == false)
    }

    @Test func busyAnchorSwitchesCleanlyToExplicitSendIntentsAndHidesModelPopover() {
        let intents: [(ComposerBusySendIntent, String)] = [
            (.steer, "Steer"),
            (.redirect, "Redirect"),
            (.sendNext, "Send Next"),
            (.askAside, "Ask Aside"),
        ]

        for (intent, expectedTitle) in intents {
            let input = ComposerModelAnchorState.Input(
                isTurnRunning: true,
                busyIntent: intent,
                availableBusyIntents: [.steer, .redirect, .sendNext, .askAside],
                scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
                modelOptions: Self.makeModelOptions()
            )
            let state = ComposerModelAnchorState.resolve(input)
            #expect(state.popover == nil)
            guard case .busy(let busy) = state.mode else {
                Issue.record("Expected busy anchor while turn is running")
                return
            }
            #expect(busy.selectedIntent == intent)
            #expect(busy.title == expectedTitle)
            #expect(busy.symbol == intent.symbol)
            #expect(!busy.isLocked)
            #expect(busy.showsChevron)
        }
    }

    @Test func busyAnchorFallsBackToSteerOnTwoModeAPIOnlyChatAndLocksForQueueOnlyOrQueuedEdit() {
        // API-only chat ([.steer, .sendNext]): unsupported mode falls back to Steer, matching ConversationModel.followUpMode.
        let apiOnlyRedirect = ComposerModelAnchorState.resolve(.init(
            isTurnRunning: true,
            busyIntent: .redirect,
            availableBusyIntents: [.steer, .sendNext]
        ))
        if case .busy(let busy) = apiOnlyRedirect.mode {
            #expect(busy.selectedIntent == .steer)
            #expect(busy.title == "Steer")
            #expect(!busy.isLocked)
            #expect(busy.showsChevron)
        } else {
            Issue.record("Expected busy anchor for two-mode API-only chat")
        }

        // API-only chat still honors explicit Send Next selection.
        let apiOnlySendNext = ComposerModelAnchorState.resolve(.init(
            isTurnRunning: true,
            busyIntent: .sendNext,
            availableBusyIntents: [.steer, .sendNext]
        ))
        if case .busy(let busy) = apiOnlySendNext.mode {
            #expect(busy.selectedIntent == .sendNext)
            #expect(!busy.isLocked)
        } else {
            Issue.record("Expected busy anchor")
        }

        // Queue-only routing ([.sendNext]) locks to Send Next even if Steer or Ask Aside was requested.
        let queueOnly = ComposerModelAnchorState.resolve(.init(
            isTurnRunning: true,
            busyIntent: .askAside,
            availableBusyIntents: [.sendNext]
        ))
        if case .busy(let busy) = queueOnly.mode {
            #expect(busy.selectedIntent == .sendNext)
            #expect(busy.isLocked)
            #expect(!busy.showsChevron)
        } else {
            Issue.record("Expected busy anchor")
        }

        // Editing a queued message while idle locks the bottom slot to Send Next.
        let editingQueued = ComposerModelAnchorState.resolve(.init(
            isTurnRunning: false,
            isEditingQueued: true,
            busyIntent: .steer,
            availableBusyIntents: [.steer, .redirect, .sendNext]
        ))
        #expect(editingQueued.popover == nil)
        if case .busy(let busy) = editingQueued.mode {
            #expect(busy.selectedIntent == .sendNext)
            #expect(busy.availableIntents == [.sendNext])
            #expect(busy.isLocked)
        } else {
            Issue.record("Expected busy anchor when editing a queued message")
        }
    }

    // MARK: - Wave 1A: Inherited Bot model, metadata transitions, provider identity & unavailable provider

    @Test func inheritedBotModelShowsBotFaceIndicatorActionsAndTransitionsOnOverrideAndReset() {
        let baseline = ComposerModelAnchorState.Input(
            scope: .bot(name: "Ada", defaultModel: Self.opus, defaultEffort: .high),
            modelOptions: Self.makeModelOptions(),
            favorites: Self.favorites,
            activeContextWindowTokens: 1_000_000
        )

        let inherited = ComposerModelAnchorState.resolve(baseline)
        if case .idle(let anchor) = inherited.mode {
            #expect(anchor.isInheritedBotModel)
            #expect(anchor.indicator == .botFace(botName: "Ada"))
            #expect(anchor.modelShortLabel == "Opus 4.6")
            #expect(anchor.effortLabel == "High")
        } else {
            Issue.record("Expected idle anchor for Bot Chat")
        }
        #expect(inherited.popover?.inheritedBotTag == "Ada's default")
        #expect(inherited.popover?.providerMetadataLine == "Anthropic · 1M context · Inherited from Ada")
        #expect(inherited.popover?.scope.isOverridden == false)
        #expect(inherited.popover?.scope.note == "Using Ada's profile default. Changes stay in this chat.")
        // Inherited Bot popover keeps Save to Ada and Use Ada's Default visible (`modelEffortPopoverInherited`).
        #expect(inherited.popover?.scope.showsActions == true)
        #expect(inherited.popover?.scope.setDefaultAction?.title == "Save to Ada")
        #expect(inherited.popover?.scope.resetDefaultAction?.title == "Use Ada's Default")

        // Switching to Sonnet overrides for this chat and updates context metadata to 200K.
        let overriddenInput = baseline.selectingModel(Self.sonnet)
        let overridden = ComposerModelAnchorState.resolve(overriddenInput)
        if case .idle(let anchor) = overridden.mode {
            #expect(!anchor.isInheritedBotModel)
            #expect(anchor.indicator == .effortGlyph)
            #expect(anchor.modelShortLabel == "Sonnet 4.6")
        } else {
            Issue.record("Expected idle anchor")
        }
        #expect(overridden.popover?.inheritedBotTag == nil)
        #expect(overridden.popover?.contextWindowLabel == "200K context")
        #expect(overridden.popover?.providerMetadataLine == "OpenRouter · 200K context")
        #expect(overridden.popover?.scope.isOverridden == true)
        #expect(overridden.popover?.scope.setDefaultAction?.title == "Save to Ada")
        #expect(overridden.popover?.scope.resetDefaultAction?.title == "Use Ada's Default")

        // Resetting restores Ada's inherited model, 1M context, indicator, and Bot actions.
        let reset = ComposerModelAnchorState.resolve(overriddenInput.resettingToDefault())
        if case .idle(let anchor) = reset.mode {
            #expect(anchor.isInheritedBotModel)
            #expect(anchor.indicator == .botFace(botName: "Ada"))
            #expect(anchor.modelShortLabel == "Opus 4.6")
        } else {
            Issue.record("Expected idle anchor after reset")
        }
        #expect(reset.popover?.contextWindowLabel == "1M context")
        #expect(reset.popover?.scope.isOverridden == false)
        #expect(reset.popover?.scope.showsActions == true)

        // Saving to Ada promotes the override and makes it the new inherited Bot default.
        let saved = overriddenInput.settingAsDefault()
        #expect(saved.savedModel == Self.sonnet)
        #expect(saved.savedEffort == .high)
        let afterSave = ComposerModelAnchorState.resolve(saved.input)
        if case .idle(let anchor) = afterSave.mode {
            #expect(anchor.isInheritedBotModel)
            #expect(anchor.indicator == .botFace(botName: "Ada"))
            #expect(anchor.modelShortLabel == "Sonnet 4.6")
        } else {
            Issue.record("Expected idle anchor after saving to Bot")
        }
        #expect(afterSave.popover?.scope.isOverridden == false)
        #expect(afterSave.popover?.scope.showsActions == true)
    }

    @Test func switchingFavoritesAndResettingPreservesScopedMetadataAndUnavailableReasonAcrossRoundTrips() {
        // Default has measured 200K live context WITHOUT favorite tokens; Opus has 1M favorite tokens.
        let opusOnlyFavorites: [ComposerModelAnchorState.FavoriteInput] = [
            .init(selection: Self.opus, contextWindowTokens: 1_000_000),
        ]
        let start = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(),
            favorites: opusOnlyFavorites,
            activeContextWindowTokens: 200_000
        )
        #expect(ComposerModelAnchorState.resolve(start).popover?.contextWindowLabel == "200K context")

        // Switching to Opus surfaces Opus's 1M context instead of carrying Sonnet's 200K forward.
        let switchedToOpus = start.selectingModel(Self.opus)
        let opusState = ComposerModelAnchorState.resolve(switchedToOpus)
        #expect(opusState.popover?.contextWindowLabel == "1M context")
        #expect(opusState.popover?.providerMetadataLine == "Anthropic · 1M context")

        // Switching to a model not in favorites drops stale context window rather than carrying 200K/1M forward.
        let switchedToHaiku = switchedToOpus.selectingModel(Self.haiku)
        let haikuState = ComposerModelAnchorState.resolve(switchedToHaiku)
        #expect(haikuState.popover?.contextWindowLabel == nil)
        #expect(haikuState.popover?.providerMetadataLine == "Anthropic")

        // Resetting back to Sonnet restores Sonnet's measured 200K context even without favorite tokens.
        let resetToSonnet = ComposerModelAnchorState.resolve(switchedToHaiku.resettingToDefault())
        #expect(resetToSonnet.popover?.contextWindowLabel == "200K context")
        #expect(resetToSonnet.popover?.providerMetadataLine == "OpenRouter · 200K context")

        // Explicit OpenRouter failure on authenticated options:
        // start on Sonnet -> switch to healthy Anthropic Opus -> reset back to Sonnet.
        let expiredOpenRouterDefault = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(),
            favorites: Self.favorites,
            activeContextWindowTokens: 200_000,
            providerUnavailableReason: "OpenRouter key expired."
        )
        let initialDegraded = ComposerModelAnchorState.resolve(expiredOpenRouterDefault)
        if case .idle(let anchor) = initialDegraded.mode {
            #expect(anchor.isProviderUnavailable)
            #expect(anchor.tone == .caution)
            #expect(anchor.modelShortLabel == "OpenRouter")
            #expect(anchor.effortLabel == "Unavailable")
        } else {
            Issue.record("Expected degraded idle anchor for OpenRouter default")
        }
        #expect(initialDegraded.popover?.unavailableNotice?.message == "OpenRouter key expired.")
        #expect(initialDegraded.popover?.unavailableNotice?.route == .providerSetup(providerSlug: "openrouter"))
        #expect(initialDegraded.popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == false)
        #expect(initialDegraded.popover?.favorites.first(where: { $0.selection == Self.opus })?.isAvailable == true)

        // Switching to Anthropic Opus clears anchor caution while keeping OpenRouter favorites marked unavailable.
        let switchedToHealthyOpus = expiredOpenRouterDefault.selectingModel(Self.opus)
        let healthyOpusState = ComposerModelAnchorState.resolve(switchedToHealthyOpus)
        if case .idle(let anchor) = healthyOpusState.mode {
            #expect(!anchor.isProviderUnavailable)
            #expect(anchor.tone == .standard)
            #expect(anchor.modelShortLabel == "Opus 4.6")
        } else {
            Issue.record("Expected healthy idle anchor on Anthropic Opus")
        }
        #expect(healthyOpusState.popover?.unavailableNotice == nil)
        #expect(healthyOpusState.popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == false)
        #expect(healthyOpusState.popover?.favorites.first(where: { $0.selection == Self.opus })?.isAvailable == true)

        // Resetting back to OpenRouter Sonnet without a provider refresh keeps caution and Setup route.
        let resetBackToExpired = ComposerModelAnchorState.resolve(switchedToHealthyOpus.resettingToDefault())
        if case .idle(let anchor) = resetBackToExpired.mode {
            #expect(anchor.isProviderUnavailable)
            #expect(anchor.tone == .caution)
            #expect(anchor.modelShortLabel == "OpenRouter")
            #expect(anchor.effortLabel == "Unavailable")
        } else {
            Issue.record("Expected degraded idle anchor after resetting to OpenRouter default")
        }
        #expect(resetBackToExpired.popover?.unavailableNotice?.message == "OpenRouter key expired.")
        #expect(resetBackToExpired.popover?.unavailableNotice?.route == .providerSetup(providerSlug: "openrouter"))
        #expect(resetBackToExpired.popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == false)
        #expect(resetBackToExpired.popover?.favorites.first(where: { $0.selection == Self.opus })?.isAvailable == true)

        // Clearing the explicit reason after a provider update restores both anchor and favorite availability.
        var afterProviderRefresh = switchedToHealthyOpus.resettingToDefault()
        afterProviderRefresh.providerUnavailableReason = nil
        let refreshedState = ComposerModelAnchorState.resolve(afterProviderRefresh)
        if case .idle(let anchor) = refreshedState.mode {
            #expect(!anchor.isProviderUnavailable)
            #expect(anchor.tone == .standard)
            #expect(anchor.modelShortLabel == "Sonnet 4.6")
        } else {
            Issue.record("Expected healthy idle anchor after provider refresh")
        }
        #expect(refreshedState.popover?.unavailableNotice == nil)
        #expect(refreshedState.popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == true)

        // Resetting from an unavailable override back to a healthy Anthropic default clears anchor caution.
        let unavailableOverride = ComposerModelAnchorState.Input(
            chatModelOverride: Self.sonnet,
            scope: .chat(gatewayDefault: Self.opus, defaultEffort: .high),
            modelOptions: Self.makeModelOptions(),
            favorites: Self.favorites,
            activeContextWindowTokens: 200_000,
            providerUnavailableReason: "OpenRouter key expired."
        )
        let degraded = ComposerModelAnchorState.resolve(unavailableOverride)
        #expect(degraded.popover?.unavailableNotice?.route == .providerSetup(providerSlug: "openrouter"))
        #expect(degraded.popover?.unavailableNotice?.message == "OpenRouter key expired.")

        let recoveredOnReset = ComposerModelAnchorState.resolve(unavailableOverride.resettingToDefault())
        if case .idle(let anchor) = recoveredOnReset.mode {
            #expect(!anchor.isProviderUnavailable)
            #expect(anchor.tone == .standard)
            #expect(anchor.modelShortLabel == "Opus 4.6")
        } else {
            Issue.record("Expected healthy idle anchor after resetting to Anthropic default")
        }
        #expect(recoveredOnReset.popover?.unavailableNotice == nil)
        #expect(recoveredOnReset.popover?.contextWindowLabel == "1M context")
        #expect(recoveredOnReset.popover?.providerMetadataLine == "Anthropic · 1M context")
        #expect(recoveredOnReset.popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == false)
    }

    @Test func explicitProviderIdentityNeverSubstitutesAnotherProviderWithSameModelID() {
        let options = Self.makeModelOptions(openRouterAuthenticated: true, anthropicAuthenticated: false)
        let bedrockOpus = ModelSelection(provider: "bedrock", model: Self.opus.model)

        // Bedrock is absent from options while OpenRouter and Anthropic both list Opus:
        // Bedrock must keep its own provider name, never inherit Anthropic's unauthenticated state
        // or OpenRouter's declared effort list, and route setup to bedrock if explicitly unavailable.
        let bedrockState = ComposerModelAnchorState.resolve(.init(
            chatModelOverride: bedrockOpus,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: options,
            favorites: [
                .init(selection: Self.openRouterOpus, contextWindowTokens: 1_000_000),
                .init(selection: Self.opus, contextWindowTokens: 1_000_000),
            ]
        ))
        if case .idle(let anchor) = bedrockState.mode {
            #expect(anchor.activeSelection == bedrockOpus)
            #expect(!anchor.isProviderUnavailable)
            #expect(anchor.tone == .standard)
        } else {
            Issue.record("Expected idle anchor for explicit Bedrock selection")
        }
        #expect(bedrockState.popover?.providerMetadataLine == "Bedrock")
        #expect(bedrockState.popover?.effortSection.declaredEfforts == nil)
        #expect(bedrockState.popover?.effortSection.stops.map(\.level) == ReasoningEffort.allCases)
        #expect(bedrockState.popover?.favorites.allSatisfy { !$0.isSelected } == true)

        let bedrockUnavailable = ComposerModelAnchorState.resolve(.init(
            chatModelOverride: bedrockOpus,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: options,
            providerUnavailableReason: "Bedrock credentials missing."
        ))
        #expect(bedrockUnavailable.popover?.unavailableNotice?.providerSlug == "bedrock")
        #expect(bedrockUnavailable.popover?.unavailableNotice?.providerName == "Bedrock")
        #expect(bedrockUnavailable.popover?.unavailableNotice?.route == .providerSetup(providerSlug: "bedrock"))

        // Two distinct providers with the same model ID keep distinct capabilities and availability.
        let openRouterOpusState = ComposerModelAnchorState.resolve(.init(
            chatModelOverride: Self.openRouterOpus,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: options
        ))
        #expect(openRouterOpusState.popover?.unavailableNotice == nil)
        #expect(openRouterOpusState.popover?.effortSection.stops.map(\.level) == [.off, .low, .medium, .high, .xhigh, .max])

        let anthropicOpusState = ComposerModelAnchorState.resolve(.init(
            chatModelOverride: Self.opus,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: options
        ))
        #expect(anthropicOpusState.popover?.unavailableNotice?.route == .providerSetup(providerSlug: "anthropic"))
        #expect(anthropicOpusState.popover?.effortSection.stops.map(\.level) == [.off, .low, .medium, .high, .max])

        // Missing baseline provider must not act as a wildcard that discards an explicit provider pick.
        let unspecifiedBaseline = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: ModelSelection(provider: "", model: Self.opus.model), defaultEffort: .medium),
            modelOptions: Self.makeModelOptions()
        )
        let pickedAnthropic = unspecifiedBaseline.selectingModel(Self.opus)
        #expect(pickedAnthropic.chatModelOverride == Self.opus)
        let pickedState = ComposerModelAnchorState.resolve(pickedAnthropic)
        #expect(pickedState.popover?.activeSelection == Self.opus)
        #expect(pickedState.popover?.providerMetadataLine == "Anthropic")
        #expect(pickedState.popover?.effortSection.stops.map(\.level) == [.off, .low, .medium, .high, .max])
    }

    @Test func unavailableProviderDegradesToCautionWhileKeepingOtherFavoritesSelectable() {
        let input = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(openRouterAuthenticated: false),
            favorites: Self.favorites
        )

        let state = ComposerModelAnchorState.resolve(input)
        guard case .idle(let anchor) = state.mode else {
            Issue.record("Expected idle anchor")
            return
        }
        #expect(anchor.isProviderUnavailable)
        #expect(anchor.tone == .caution)
        #expect(anchor.indicator == .cautionTriangle)
        #expect(anchor.modelShortLabel == "OpenRouter")
        #expect(anchor.effortLabel == "Unavailable")

        let popover = state.popover
        #expect(popover?.providerMetadataLine == "OpenRouter · Provider unavailable")
        #expect(popover?.unavailableNotice?.providerSlug == "openrouter")
        #expect(popover?.unavailableNotice?.actionTitle == "Open Provider Setup…")
        #expect(popover?.unavailableNotice?.route == .providerSetup(providerSlug: "openrouter"))
        #expect(popover?.favorites.first(where: { $0.selection == Self.sonnet })?.isAvailable == false)
        #expect(popover?.favorites.first(where: { $0.selection == Self.opus })?.isAvailable == true)

        // Picking another configured favorite clears the degraded provider state.
        let recovered = ComposerModelAnchorState.resolve(input.selectingModel(Self.opus))
        if case .idle(let recoveredAnchor) = recovered.mode {
            #expect(!recoveredAnchor.isProviderUnavailable)
            #expect(recoveredAnchor.tone == .standard)
            #expect(recoveredAnchor.modelShortLabel == "Opus 4.6")
        } else {
            Issue.record("Expected idle anchor after switching to usable favorite")
        }
        #expect(recovered.popover?.unavailableNotice == nil)
    }

    @Test func unavailableModelInAuthenticatedProviderAlsoTriggersCautionState() {
        let input = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(openRouterAuthenticated: true, unavailableModels: [Self.sonnet.model]),
            favorites: Self.favorites
        )
        let state = ComposerModelAnchorState.resolve(input)
        if case .idle(let anchor) = state.mode {
            #expect(anchor.isProviderUnavailable)
            #expect(anchor.tone == .caution)
        } else {
            Issue.record("Expected idle anchor")
        }
        #expect(state.popover?.unavailableNotice?.message.contains("Claude Sonnet 4.6") == true)
    }

    // MARK: - Wave 1A: Hermes 1.0 declared effort stops & Default / Reset

    @Test func hermesDeclaredEffortStopsClampAndResetDoesNotFreezeClampedEffort() {
        // Haiku declares only ["low", "medium"]; Off + Low + Med are offered and High clamps down to Med.
        let input = ComposerModelAnchorState.Input(
            chatModelOverride: Self.haiku,
            requestedEffort: .high,
            hasExplicitEffortOverride: true,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions()
        )

        let state = ComposerModelAnchorState.resolve(input)
        let section = state.popover?.effortSection
        #expect(section?.supportsEffort == true)
        #expect(section?.stops.map(\.level) == [.off, .low, .medium])
        #expect(section?.stops.map(\.shortLabel) == ["Off", "Low", "Med"])
        #expect(section?.selectedEffort == .medium)
        #expect(section?.currentLabel == "Medium")
        #expect(section?.currentExplanation == "Balanced reasoning for everyday coding and questions.")
        #expect(section?.stops.allSatisfy { !$0.explanation.isEmpty } == true)

        // Switching back to Sonnet preserves the requested High effort because clamping is non-destructive.
        let backToSonnet = ComposerModelAnchorState.resolve(input.selectingModel(Self.sonnet))
        #expect(backToSonnet.popover?.effortSection.stops.map(\.level) == [.off, .low, .medium, .high, .max])
        #expect(backToSonnet.popover?.effortSection.selectedEffort == .high)
        #expect(backToSonnet.popover?.effortSection.currentExplanation == "Thinks deeper through multi-file edits and hard bugs.")

        // High default -> Haiku clamps to Medium -> reset -> switching to Sonnet must yield High (never frozen Medium).
        let haikuWithHighDefault = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.haiku, defaultEffort: .high),
            modelOptions: Self.makeModelOptions()
        )
        let freshHaiku = ComposerModelAnchorState.resolve(haikuWithHighDefault)
        #expect(freshHaiku.popover?.effortSection.selectedEffort == .medium)
        #expect(freshHaiku.popover?.scope.isOverridden == false)

        let freshToSonnet = ComposerModelAnchorState.resolve(haikuWithHighDefault.selectingModel(Self.sonnet))
        #expect(freshToSonnet.popover?.effortSection.selectedEffort == .high)

        let resetHaikuInput = haikuWithHighDefault.selectingEffort(.low).resettingToDefault()
        #expect(resetHaikuInput.requestedEffort == nil)
        #expect(!resetHaikuInput.hasExplicitEffortOverride)
        let resetHaiku = ComposerModelAnchorState.resolve(resetHaikuInput)
        #expect(resetHaiku.popover?.effortSection.selectedEffort == .medium)
        #expect(resetHaiku.popover?.scope.isOverridden == false)

        let resetToSonnet = ComposerModelAnchorState.resolve(resetHaikuInput.selectingModel(Self.sonnet))
        #expect(resetToSonnet.popover?.effortSection.selectedEffort == .high)
    }

    @Test func undeclaredModelOffersFullLadderAndNonReasoningModelHidesEffortStops() {
        // Model without declared reasoningEfforts gets Off + full ladder.
        let undeclared = ModelOptions(
            providers: [ModelProvider(slug: "custom", name: "Custom", isCurrent: true, models: ["my-reasoner"])],
            model: "my-reasoner",
            provider: "custom"
        )
        let fullLadderState = ComposerModelAnchorState.resolve(.init(
            scope: .chat(gatewayDefault: ModelSelection(provider: "custom", model: "my-reasoner"), defaultEffort: nil),
            modelOptions: undeclared
        ))
        #expect(fullLadderState.popover?.effortSection.stops.map(\.level) == ReasoningEffort.allCases)
        #expect(fullLadderState.popover?.effortSection.currentLabel == "Auto")
        if case .idle(let anchor) = fullLadderState.mode {
            #expect(anchor.effortLabel == "Auto")
        } else {
            Issue.record("Expected idle anchor")
        }

        // Model with capabilities.reasoning == false hides effort stops and omits effort label on anchor.
        let noReasoningState = ComposerModelAnchorState.resolve(.init(
            chatModelOverride: Self.plainChat,
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions()
        ))
        #expect(noReasoningState.popover?.effortSection.supportsEffort == false)
        #expect(noReasoningState.popover?.effortSection.stops.isEmpty == true)
        if case .idle(let anchor) = noReasoningState.mode {
            #expect(anchor.modelShortLabel == "GPT 4o Mini")
            #expect(anchor.effortLabel == nil)
        } else {
            Issue.record("Expected idle anchor")
        }
    }

    @Test func setAsDefaultAndResetToDefaultResolveChatScopeCleanly() {
        let base = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: Self.sonnet, defaultEffort: .medium),
            modelOptions: Self.makeModelOptions(),
            favorites: Self.favorites
        )

        let switched = base.selectingModel(Self.opus).selectingEffort(.high)
        let switchedState = ComposerModelAnchorState.resolve(switched)
        #expect(switchedState.popover?.scope.isOverridden == true)
        #expect(switchedState.popover?.scope.setDefaultAction?.title == "Set as Default")
        #expect(switchedState.popover?.scope.resetDefaultAction?.title == "Reset to Default")
        #expect(switchedState.popover?.scope.note == "Override for this chat · applies to your next message.")

        // Explicitly picking Auto when the baseline default is Medium counts as an override.
        let autoOverride = ComposerModelAnchorState.resolve(base.selectingEffort(nil))
        #expect(autoOverride.popover?.scope.isOverridden == true)
        #expect(autoOverride.popover?.effortSection.selectedEffort == nil)
        #expect(autoOverride.popover?.effortSection.currentLabel == "Auto")

        // Reset restores Sonnet + Medium and hides scope actions.
        let resetState = ComposerModelAnchorState.resolve(switched.resettingToDefault())
        #expect(resetState.popover?.scope.isOverridden == false)
        #expect(resetState.popover?.scope.showsActions == false)
        if case .idle(let anchor) = resetState.mode {
            #expect(anchor.modelShortLabel == "Sonnet 4.6")
            #expect(anchor.effortLabel == "Med")
        } else {
            Issue.record("Expected idle anchor")
        }

        // Set as Default promotes Opus + High and clears override state.
        let promoted = switched.settingAsDefault()
        #expect(promoted.savedModel == Self.opus)
        #expect(promoted.savedEffort == .high)
        let promotedState = ComposerModelAnchorState.resolve(promoted.input)
        #expect(promotedState.popover?.scope.isOverridden == false)
        #expect(promotedState.popover?.scope.showsActions == false)
        if case .idle(let anchor) = promotedState.mode {
            #expect(anchor.modelShortLabel == "Opus 4.6")
            #expect(anchor.effortLabel == "High")
        } else {
            Issue.record("Expected idle anchor")
        }
    }

    // MARK: - Wave 1B: Mid-sentence /skill detection, coordinate mapping & whole-message tray insertion

    @Test func midSentenceSlashQueryDetectsSkillsAndRejectsPathsURLsAndMarkedText() {
        let endDraft = "List open blockers using /git"
        let endQuery = SkillSlashQuery.detect(in: endDraft, caretUTF16: endDraft.utf16.count)
        #expect(endQuery?.query == "git")
        #expect(endQuery?.rangeUTF16 == NSRange(location: 25, length: 4))
        #expect(endQuery?.offsetSpace == .bodyUTF16)

        let midDraft = "Check /pr before Friday"
        let midQuery = SkillSlashQuery.detect(in: midDraft, caretUTF16: 9)
        #expect(midQuery?.query == "pr")
        #expect(midQuery?.rangeUTF16 == NSRange(location: 6, length: 3))

        // Start-of-line, bare slash, and opening punctuation queries resolve cleanly.
        let leadingQuery = SkillSlashQuery.detect(in: "/git", caretUTF16: 4)
        #expect(leadingQuery?.query == "git")
        #expect(leadingQuery?.rangeUTF16 == NSRange(location: 0, length: 4))
        let bareSlash = SkillSlashQuery.detect(in: "Run /", caretUTF16: 5)
        #expect(bareSlash?.query == "")
        #expect(bareSlash?.rangeUTF16 == NSRange(location: 4, length: 1))
        let parenQuery = SkillSlashQuery.detect(in: "(/pr", caretUTF16: 4)
        #expect(parenQuery?.query == "pr")
        #expect(parenQuery?.rangeUTF16 == NSRange(location: 1, length: 3))

        // Standalone sentence-ending period and colon resolve cleanly at the caret.
        let periodQuery = SkillSlashQuery.detect(in: "Check /git.", caretUTF16: 10)
        #expect(periodQuery?.query == "git")
        #expect(periodQuery?.rangeUTF16 == NSRange(location: 6, length: 4))
        let colonQuery = SkillSlashQuery.detect(in: "Check /git: please", caretUTF16: 10)
        #expect(colonQuery?.query == "git")
        #expect(colonQuery?.rangeUTF16 == NSRange(location: 6, length: 4))
        let parenPeriodQuery = SkillSlashQuery.detect(in: "Check (/git.)", caretUTF16: 11)
        #expect(parenPeriodQuery?.query == "git")
        #expect(parenPeriodQuery?.rangeUTF16 == NSRange(location: 7, length: 4))

        // URLs, file paths, dotted/colon-qualified names, and mid-word carets must not trigger mid-sentence skill queries.
        #expect(SkillSlashQuery.detect(in: "Open https://example.com/git", caretUTF16: 28) == nil)
        #expect(SkillSlashQuery.detect(in: "Edit src/main", caretUTF16: 13) == nil)
        #expect(SkillSlashQuery.detect(in: "See /usr/bin", caretUTF16: 12) == nil)
        #expect(SkillSlashQuery.detect(in: "See /usr/bin", caretUTF16: 8) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /github", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git.pr", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git:review", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git./bin", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git://example.com", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git..", caretUTF16: 10) == nil)
        #expect(SkillSlashQuery.detect(in: "Check /git::foo", caretUTF16: 10) == nil)

        // Active IME marked text overlapping the token blocks detection.
        let marked = NSRange(location: 25, length: 4)
        #expect(SkillSlashQuery.detect(in: endDraft, caretUTF16: endDraft.utf16.count, markedRangeUTF16: marked) == nil)
    }

    @Test func midSentenceSkillInsertionUpdatesWholeMessageTrayShiftsReferencesAndEmitsArrivalCue() {
        let body = "Ask @ada to check /git on @file:Sources/App.swift"
        let botRef = MessageReference(kind: .bot, value: "ada", location: 4)
        let fileRef = MessageReference(kind: .file, value: "Sources/App.swift", location: 26)
        let parts = MessageParts(body: body, references: [botRef, fileRef])
        let caretAtQueryEnd = 22 // right after "/git" in bodyUTF16

        let outcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: parts,
            caretUTF16: caretAtQueryEnd
        )

        guard case .added(let added) = outcome else {
            Issue.record("Expected added outcome for mid-sentence skill insertion")
            return
        }
        #expect(added.skill == "github-pr-workflow")
        #expect(added.skills == ["github-pr-workflow"])
        // Removes "/git " cleanly in body space (18, 5) and reports exact editor-storage range (15, 5) after compressed @ada.
        #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 18, length: 5))
        #expect(added.editorRemovalRangeUTF16 == NSRange(location: 15, length: 5))
        #expect(added.updatedBody == "Ask @ada to check on @file:Sources/App.swift")
        #expect(added.updatedParts.plainText == "/github-pr-workflow Ask @ada to check on @file:Sources/App.swift")
        // Inline references before the query stay put; references after shift left by 5 UTF-16 units.
        #expect(added.updatedParts.references == [
            MessageReference(kind: .bot, value: "ada", location: 4),
            MessageReference(kind: .file, value: "Sources/App.swift", location: 21),
        ])
        #expect(added.bodyCaretUTF16Location == 18)
        #expect(added.editorCaretUTF16Location == 15)
        #expect(added.arrivalCue.skillName == "github-pr-workflow")
        #expect(added.arrivalCue.caretUTF16Location == 18)
        #expect(added.arrivalCue.offsetSpace == .bodyUTF16)
        #expect(added.arrivalCue.caretCueLabel == "Added to message")
        #expect(added.arrivalCue.voiceOverAnnouncement == "Skill added to message")
        #expect(added.arrivalCue.ax5BannerText == "Skill added to message (1 of 5)")
        #expect(added.arrivalCue.showsCaretFlight(reduceMotion: false))
        #expect(!added.arrivalCue.showsCaretFlight(reduceMotion: true))
        #expect(added.followUpAcknowledgment == nil)
    }

    @Test func stalePicksNeverDeleteUnrelatedTextAndEditorStorageOffsetsPreservePillsAndAdjacentIME() throws {
        // 1. Stale saved (6, 4) from "Check /git" after the draft became "Check work" must not delete "work".
        let savedQuery = try #require(SkillSlashQuery.detect(in: "Check /git", caretUTF16: 10))
        #expect(savedQuery.rangeUTF16 == NSRange(location: 6, length: 4))

        let staleWork = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: "Check work"),
            acceptedQuery: savedQuery
        )
        if case .added(let added) = staleWork {
            #expect(added.skills == ["github-pr-workflow"])
            #expect(added.bodyRemovalRangeUTF16 == nil)
            #expect(added.editorRemovalRangeUTF16 == nil)
            #expect(added.updatedBody == "Check work")
            #expect(added.arrivalCue.caretUTF16Location == nil)
        } else {
            Issue.record("Expected added outcome without destructive deletion on stale query")
        }

        // 2. Stale saved (6, 4) for "/git" when draft grew into a longer token, dotted/colon name,
        //    or path must not delete a prefix.
        for grownDraft in ["Check /github", "Check /git.pr", "Check /git:review", "Check /git./bin", "Check /git://example.com"] {
            let staleExtended = SkillTrayInsertion.insert(
                SkillTrayCandidate(name: "github-pr-workflow"),
                into: MessageParts(body: grownDraft),
                acceptedQuery: savedQuery
            )
            if case .added(let added) = staleExtended {
                #expect(added.bodyRemovalRangeUTF16 == nil)
                #expect(added.editorRemovalRangeUTF16 == nil)
                #expect(added.updatedBody == grownDraft)
            } else {
                Issue.record("Expected non-destructive outcome when token grew to \(grownDraft)")
            }
        }

        // 3. Preceding @ada pill compressed to 1 UTF-16 attachment in editorStorageUTF16:
        //    body: "@ada /git now" (len 13); editor: "\u{FFFC} /git now" (len 10), "/git" at editor (2, 4).
        let pillRef = MessageReference(kind: .bot, value: "ada", location: 0)
        let pillDraft = MessageParts(body: "@ada /git now", references: [pillRef])
        let editorQuery = try #require(
            SkillSlashQuery.detect(in: pillDraft, caretUTF16: 6, offsetSpace: .editorStorageUTF16)
        )
        #expect(editorQuery.query == "git")
        #expect(editorQuery.rangeUTF16 == NSRange(location: 2, length: 4))
        #expect(editorQuery.offsetSpace == .editorStorageUTF16)

        // Normal accept in editor space removes body (5, 5) and editor (2, 5), preserving @ada at 0.
        let editorInsert = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: pillDraft,
            acceptedQuery: editorQuery
        )
        if case .added(let added) = editorInsert {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 5, length: 5))
            #expect(added.editorRemovalRangeUTF16 == NSRange(location: 2, length: 5))
            #expect(added.bodyCaretUTF16Location == 5)
            #expect(added.editorCaretUTF16Location == 2)
            #expect(added.arrivalCue.caretUTF16Location == 2)
            #expect(added.arrivalCue.offsetSpace == .editorStorageUTF16)
            #expect(added.updatedBody == "@ada now")
            #expect(added.updatedParts.references == [pillRef])
        } else {
            Issue.record("Expected added outcome with editor-storage pill mapping")
        }

        // 4. Preceding @ada pill with adjacent IME marked space right after "/git" at editor (6, 1):
        //    must strip only "/git" (editor 2..6 / body 5..9) without expanding into the marked space.
        let adjacentSpaceIME = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: pillDraft,
            acceptedQuery: editorQuery,
            markedRangeUTF16: NSRange(location: 6, length: 1),
            offsetSpace: .editorStorageUTF16
        )
        if case .added(let added) = adjacentSpaceIME {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 5, length: 4))
            #expect(added.editorRemovalRangeUTF16 == NSRange(location: 2, length: 4))
            #expect(added.updatedBody == "@ada  now")
            #expect(added.updatedParts.references == [pillRef])
        } else {
            Issue.record("Expected non-overlapping removal preserving adjacent marked space")
        }

        // 5. Preceding @ada pill with IME marked word after "/git " at editor (7, 3) ("now"):
        //    removes "/git " cleanly without touching the marked word.
        let adjacentWordIME = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: pillDraft,
            acceptedQuery: editorQuery,
            markedRangeUTF16: NSRange(location: 7, length: 3),
            offsetSpace: .editorStorageUTF16
        )
        if case .added(let added) = adjacentWordIME {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 5, length: 5))
            #expect(added.editorRemovalRangeUTF16 == NSRange(location: 2, length: 5))
            #expect(added.updatedBody == "@ada now")
            #expect(added.updatedParts.references == [pillRef])
        } else {
            Issue.record("Expected clean removal with adjacent marked word after space")
        }

        // 6. Preceding @ada pill with IME marked text overlapping "/git" at editor (5, 1):
        //    must not delete anything or drop @ada.
        let overlappingEditorIME = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: pillDraft,
            acceptedQuery: editorQuery,
            markedRangeUTF16: NSRange(location: 5, length: 1),
            offsetSpace: .editorStorageUTF16
        )
        if case .added(let added) = overlappingEditorIME {
            #expect(added.bodyRemovalRangeUTF16 == nil)
            #expect(added.editorRemovalRangeUTF16 == nil)
            #expect(added.updatedBody == pillDraft.body)
            #expect(added.updatedParts.references == [pillRef])
            #expect(added.arrivalCue.caretUTF16Location == nil)
        } else {
            Issue.record("Expected removal skip when marked text overlaps query in editor space")
        }

        // 7. Editor range (2, 4) mistakenly tagged as bodyUTF16 overlaps @ada and is refused safely.
        let mislabeledSpace = SkillSlashQuery(query: "git", rangeUTF16: NSRange(location: 2, length: 4), caretUTF16: 6, offsetSpace: .bodyUTF16)
        let refusedMislabeled = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: pillDraft,
            acceptedQuery: mislabeledSpace
        )
        if case .added(let added) = refusedMislabeled {
            #expect(added.bodyRemovalRangeUTF16 == nil)
            #expect(added.editorRemovalRangeUTF16 == nil)
            #expect(added.updatedBody == pillDraft.body)
            #expect(added.updatedParts.references == [pillRef])
        } else {
            Issue.record("Expected safe refusal when body-space range overlaps a pill")
        }
    }

    @Test func endOfSentenceAndPunctuationWhitespaceRulesStayCleanWithoutTouchingIMEMarkedText() {
        // End of draft: keeps trailing space so typing continues naturally (`"List open blockers using |"`).
        let endDraft = "List open blockers using /git"
        let endOutcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: endDraft),
            caretUTF16: endDraft.utf16.count
        )
        if case .added(let added) = endOutcome {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 25, length: 4))
            #expect(added.editorRemovalRangeUTF16 == NSRange(location: 25, length: 4))
            #expect(added.updatedBody == "List open blockers using ")
            #expect(added.bodyCaretUTF16Location == 25)
        } else {
            Issue.record("Expected added outcome")
        }

        // Before closing punctuation: removes leading space for comma, period, and colon (`"Check /git, please"`,
        // `"Check /git."`, `"Check /git: please"`).
        let punctCases: [(draft: String, caret: Int, expectedBody: String, expectedRemoval: NSRange, expectedCaret: Int)] = [
            ("Check /git, please", 10, "Check, please", NSRange(location: 5, length: 5), 5),
            ("Check /git.", 10, "Check.", NSRange(location: 5, length: 5), 5),
            ("Check /git. Next", 10, "Check. Next", NSRange(location: 5, length: 5), 5),
            ("Check /git: please", 10, "Check: please", NSRange(location: 5, length: 5), 5),
            ("Check /git:", 10, "Check:", NSRange(location: 5, length: 5), 5),
            ("Check (/git.)", 11, "Check (.)", NSRange(location: 7, length: 4), 7),
        ]
        for testCase in punctCases {
            let outcome = SkillTrayInsertion.insertFromMidSentence(
                SkillTrayCandidate(name: "github-pr-workflow"),
                into: MessageParts(body: testCase.draft),
                caretUTF16: testCase.caret
            )
            if case .added(let added) = outcome {
                #expect(added.bodyRemovalRangeUTF16 == testCase.expectedRemoval)
                #expect(added.editorRemovalRangeUTF16 == testCase.expectedRemoval)
                #expect(added.updatedBody == testCase.expectedBody)
                #expect(added.bodyCaretUTF16Location == testCase.expectedCaret)
                #expect(added.arrivalCue.caretUTF16Location == testCase.expectedCaret)
            } else {
                Issue.record("Expected added outcome for \(testCase.draft)")
            }
        }

        // Captured query before '.' and ': ' also revalidates and cleans up leading space cleanly.
        let capturedBeforePeriod = SkillSlashQuery(query: "git", rangeUTF16: NSRange(location: 6, length: 4), caretUTF16: 10)
        let periodRevalidated = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: "Check /git."),
            acceptedQuery: capturedBeforePeriod
        )
        if case .added(let added) = periodRevalidated {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 5, length: 5))
            #expect(added.updatedBody == "Check.")
        } else {
            Issue.record("Expected captured query before period to revalidate cleanly")
        }

        let colonRevalidated = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: "Check /git: please"),
            acceptedQuery: capturedBeforePeriod
        )
        if case .added(let added) = colonRevalidated {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 5, length: 5))
            #expect(added.updatedBody == "Check: please")
        } else {
            Issue.record("Expected captured query before colon to revalidate cleanly")
        }

        // IME marked text overlapping the query range is never removed or modified.
        let imeDraft = "Check /git 世界"
        let query = SkillSlashQuery(query: "git", rangeUTF16: NSRange(location: 6, length: 4), caretUTF16: 10)
        let markedRange = NSRange(location: 7, length: 3)
        let imeOutcome = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: imeDraft),
            acceptedQuery: query,
            caretUTF16: 10,
            markedRangeUTF16: markedRange
        )
        if case .added(let added) = imeOutcome {
            #expect(added.skills == ["github-pr-workflow"])
            #expect(added.bodyRemovalRangeUTF16 == nil)
            #expect(added.editorRemovalRangeUTF16 == nil)
            #expect(added.updatedBody == imeDraft)
            #expect(added.arrivalCue.caretUTF16Location == nil)
        } else {
            Issue.record("Expected added outcome without touching marked text")
        }

        // Surrogate-pair safety: emoji before a mid-sentence /query shifts UTF-16 ranges accurately,
        // and an invalid range splitting a surrogate pair is refused.
        let emojiDraft = "🚀 /git launch"
        let emojiOutcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: MessageParts(body: emojiDraft),
            caretUTF16: 7
        )
        if case .added(let added) = emojiOutcome {
            #expect(added.bodyRemovalRangeUTF16 == NSRange(location: 3, length: 5))
            #expect(added.updatedBody == "🚀 launch")
        } else {
            Issue.record("Expected added outcome with emoji prefix")
        }
        #expect(MessageParts(body: "🚀").removingBodyUTF16Range(NSRange(location: 0, length: 1)) == nil)
    }

    @Test func commandModeRefusesSkillAttachmentWithoutMutatingDraftOrEmittingArrivalCue() {
        let commandParts = MessageParts(command: .init(name: "goal", argument: "Ship"))

        // MessageParts.addingSkill preserves the command/skills exclusion (`docs/commands-and-references.md` §2).
        let afterHelper = commandParts.addingSkill("github-pr-workflow")
        #expect(afterHelper == commandParts)
        #expect(afterHelper.skills.isEmpty)
        #expect(afterHelper.plainText == "/goal Ship")

        // Mid-sentence detection is suppressed in command mode.
        let commandWithBody = MessageParts(body: "Ship /git", command: .init(name: "goal", argument: "Ship /git"))
        #expect(SkillSlashQuery.detect(in: commandWithBody, caretUTF16: commandWithBody.body.utf16.count) == nil)

        // Direct insertion and mid-sentence insertion both refuse attachment with a caution notice.
        let directOutcome = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: commandParts
        )
        guard case .unavailable(let skill, let reason, let skills, let notice) = directOutcome else {
            Issue.record("Expected unavailable outcome in command mode")
            return
        }
        #expect(skill == "github-pr-workflow")
        #expect(reason.contains("/goal"))
        #expect(skills.isEmpty)
        #expect(notice.kind == .unavailable)
        #expect(notice.tone == .caution)

        let midOutcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: commandWithBody,
            caretUTF16: commandWithBody.body.utf16.count
        )
        if case .unavailable(_, _, let midSkills, _) = midOutcome {
            #expect(midSkills.isEmpty)
        } else {
            Issue.record("Expected unavailable outcome for mid-sentence insertion in command mode")
        }
    }

    // MARK: - Wave 1B: Duplicate, 5-skill cap, unavailable skill, tray removal & follow-up routing

    @Test func duplicateSkillReturnsQuietNoticeAndKeepsDraftIntact() {
        let parts = MessageParts(body: "Review open PRs /git", skills: ["github-pr-workflow"])
        let outcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "/GitHub-PR-Workflow"),
            into: parts,
            caretUTF16: parts.body.utf16.count
        )

        guard case .duplicate(let skill, let skills, let notice) = outcome else {
            Issue.record("Expected duplicate outcome")
            return
        }
        #expect(skill == "GitHub-PR-Workflow")
        #expect(skills == ["github-pr-workflow"])
        #expect(notice.kind == .duplicate)
        #expect(notice.tone == .standard)
        #expect(notice.message == "Already added to this message · up to 5 skills per message.")
    }

    @Test func sixthSkillReachesFiveSkillCapWithoutMutatingSkillsOrDraft() {
        let existing = ["skill-1", "skill-2", "skill-3", "skill-4", "skill-5"]
        let parts = MessageParts(body: "Run checks /skill-6", skills: existing)

        let outcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "skill-6"),
            into: parts,
            caretUTF16: parts.body.utf16.count
        )
        guard case .limitReached(let attempted, let skills, let maxSkills, let notice) = outcome else {
            Issue.record("Expected limitReached outcome on 6th skill")
            return
        }
        #expect(attempted == "skill-6")
        #expect(skills == existing)
        #expect(maxSkills == MessageParts.maxSkills)
        #expect(notice.kind == .limitReached)
        #expect(notice.tone == .caution)
        #expect(notice.message == "5 skills max per message. Remove one to add another.")

        // Re-picking an already attached skill while at 5 skills reports duplicate rather than limit.
        let dupAtCap = SkillTrayInsertion.insert(SkillTrayCandidate(name: "skill-2"), into: parts)
        if case .duplicate(let skill, _, _) = dupAtCap {
            #expect(skill == "skill-2")
        } else {
            Issue.record("Expected duplicate outcome when re-picking existing skill at cap")
        }
    }

    @Test func unavailableSkillReturnsCautionNoticeAndNeverMutatesTray() {
        let parts = MessageParts(body: "Deploy /github-deploy")
        let outcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-deploy", unavailableReason: "Unavailable · requires Bot Mode gateway connection"),
            into: parts,
            caretUTF16: parts.body.utf16.count
        )
        guard case .unavailable(let skill, let reason, let skills, let notice) = outcome else {
            Issue.record("Expected unavailable outcome")
            return
        }
        #expect(skill == "github-deploy")
        #expect(reason == "Unavailable · requires Bot Mode gateway connection")
        #expect(skills.isEmpty)
        #expect(notice.kind == .unavailable)
        #expect(notice.tone == .caution)

        // Disabled Skill model automatically becomes an unavailable candidate.
        let disabledSkill = Skill(name: "off-skill", enabled: false)
        let disabledCandidate = SkillTrayCandidate(skill: disabledSkill)
        #expect(!disabledCandidate.isAvailable)
        let disabledOutcome = SkillTrayInsertion.insert(disabledCandidate, into: parts)
        if case .unavailable(let name, _, _, _) = disabledOutcome {
            #expect(name == "off-skill")
        } else {
            Issue.record("Expected unavailable outcome for disabled skill")
        }
    }

    @Test func trayRemovalFreesSlotAndFollowUpModeExplicitlyRoutesSkillsToSendNext() {
        let initial = MessageParts(body: "Also check release notes /git")
        let outcome = SkillTrayInsertion.insertFromMidSentence(
            SkillTrayCandidate(name: "github-pr-workflow"),
            into: initial,
            caretUTF16: initial.body.utf16.count,
            isTurnRunning: true,
            activeBusyIntent: .steer
        )

        guard case .added(let added) = outcome else {
            Issue.record("Expected added outcome during busy turn")
            return
        }
        #expect(added.skills == ["github-pr-workflow"])
        #expect(added.followUpAcknowledgment?.routedIntent == .sendNext)
        #expect(added.followUpAcknowledgment?.requestedIntent == .steer)
        #expect(added.followUpAcknowledgment?.notice.kind == .followUpSendNext)
        #expect(added.followUpAcknowledgment?.notice.message == "Skills send as Send Next when this reply finishes.")

        // Removing the only skill clears the follow-up acknowledgment.
        let removed = SkillTrayInsertion.remove(
            skill: "github-pr-workflow",
            from: added.updatedParts,
            isTurnRunning: true,
            activeBusyIntent: .steer
        )
        #expect(removed.removed)
        #expect(removed.skills.isEmpty)
        #expect(removed.followUpAcknowledgment == nil)

        // Removing one skill from a full 5-skill tray allows a new skill to be added.
        let full = MessageParts(body: "Test", skills: ["s1", "s2", "s3", "s4", "s5"])
        let afterRemove = SkillTrayInsertion.remove(skill: "s3", from: full, isTurnRunning: true, activeBusyIntent: .redirect)
        #expect(afterRemove.skills == ["s1", "s2", "s4", "s5"])
        #expect(afterRemove.followUpAcknowledgment?.routedIntent == .sendNext)
        let reAdded = SkillTrayInsertion.insert(
            SkillTrayCandidate(name: "s6"),
            into: afterRemove.updatedParts,
            isTurnRunning: true,
            activeBusyIntent: .redirect
        )
        if case .added(let inserted) = reAdded {
            #expect(inserted.skills == ["s1", "s2", "s4", "s5", "s6"])
            #expect(inserted.followUpAcknowledgment?.routedIntent == .sendNext)
        } else {
            Issue.record("Expected added outcome after freeing a tray slot")
        }
    }

    @Test func measuredContextWindowOmitsAmbiguousProviderAndFiltersAcrossSwitches() {
        let sharedModel = "claude-sonnet-4-6"
        let openrouter = ModelProvider(
            slug: "openrouter",
            name: "OpenRouter",
            isCurrent: true,
            models: [sharedModel, "openai/gpt-5"],
            authenticated: true
        )
        let anthropic = ModelProvider(
            slug: "anthropic",
            name: "Anthropic",
            isCurrent: false,
            models: [sharedModel, "claude-opus-4-6"],
            authenticated: true
        )
        let options = ModelOptions(providers: [openrouter, anthropic], model: sharedModel, provider: "openrouter")

        // Shared model ID across two providers without a recorded provider must be omitted.
        let ambiguous = ComposerModelAnchorState.resolveMeasuredContextWindow(
            tokens: 200_000,
            reportedModel: sharedModel,
            recordedSelection: nil,
            options: options
        )
        #expect(ambiguous == nil)

        // Unique model ID across providers resolves unambiguously even without a recorded provider.
        let unique = ComposerModelAnchorState.resolveMeasuredContextWindow(
            tokens: 400_000,
            reportedModel: "openai/gpt-5",
            recordedSelection: nil,
            options: options
        )
        #expect(unique == ComposerModelAnchorState.MeasuredContextWindow(
            tokens: 400_000,
            selection: ModelSelection(provider: "openrouter", model: "openai/gpt-5")
        ))

        // Recorded turn selection keeps exact provider identity: switching to the same model ID on
        // another provider omits the measurement, and switching back restores it.
        let openrouterSonnet = ModelSelection(provider: "openrouter", model: sharedModel)
        let anthropicSonnet = ModelSelection(provider: "anthropic", model: sharedModel)
        let gpt5 = ModelSelection(provider: "openrouter", model: "openai/gpt-5")

        let recorded = ComposerModelAnchorState.resolveMeasuredContextWindow(
            tokens: 200_000,
            reportedModel: sharedModel,
            recordedSelection: openrouterSonnet,
            options: options
        )
        #expect(recorded?.selection == openrouterSonnet)

        let baseInput = ComposerModelAnchorState.Input(
            scope: .chat(gatewayDefault: openrouterSonnet, defaultEffort: nil),
            modelOptions: options,
            activeContextWindowTokens: recorded?.tokens,
            activeContextWindowSelection: recorded?.selection
        )
        let onOriginal = ComposerModelAnchorState.resolve(baseInput)
        #expect(onOriginal.popover?.contextWindowLabel == "200K context")

        let onOtherModel = ComposerModelAnchorState.resolve(baseInput.selectingModel(gpt5))
        #expect(onOtherModel.popover?.contextWindowLabel == nil)

        let onOtherProviderSameModel = ComposerModelAnchorState.resolve(baseInput.selectingModel(anthropicSonnet))
        #expect(onOtherProviderSameModel.popover?.contextWindowLabel == nil)

        let backToOriginal = ComposerModelAnchorState.resolve(baseInput.selectingModel(anthropicSonnet).selectingModel(openrouterSonnet))
        #expect(backToOriginal.popover?.contextWindowLabel == "200K context")

        // Missing model name without recorded selection omits measurement.
        #expect(ComposerModelAnchorState.resolveMeasuredContextWindow(
            tokens: 200_000,
            reportedModel: nil,
            recordedSelection: nil,
            options: options
        ) == nil)
    }

    @Test func selectingAutoEffortFromSavedHighDefaultOverridesAndResetsCleanly() {
        let sonnet = ModelSelection(provider: "openrouter", model: "anthropic/claude-sonnet-4.6")
        var provider = ModelProvider(
            slug: "openrouter",
            name: "OpenRouter",
            isCurrent: true,
            models: [sonnet.model],
            authenticated: true
        )
        provider.capabilities = [
            sonnet.model: .init(fast: false, reasoning: true, canDisableReasoning: true, reasoningEfforts: ["low", "medium", "high"])
        ]
        let options = ModelOptions(providers: [provider], model: sonnet.model, provider: "openrouter")

        let savedHigh = ComposerModelAnchorState.Input(
            requestedEffort: .high,
            hasExplicitEffortOverride: false,
            scope: .chat(gatewayDefault: sonnet, defaultEffort: .high),
            modelOptions: options
        )
        let initial = ComposerModelAnchorState.resolve(savedHigh)
        #expect(initial.popover?.effortSection.selectedEffort == ReasoningEffort.high)
        #expect(initial.popover?.scope.isOverridden == false)

        // Picking Auto (nil) overrides the saved High default distinctly from Off.
        let pickedAuto = savedHigh.selectingEffort(nil)
        let autoState = ComposerModelAnchorState.resolve(pickedAuto)
        #expect(autoState.popover?.effortSection.selectedEffort == nil)
        #expect(autoState.popover?.effortSection.currentLabel == "Auto")
        #expect(autoState.popover?.effortSection.stops.allSatisfy { !$0.isSelected } == true)
        #expect(autoState.popover?.scope.isOverridden == true)
        #expect(autoState.popover?.scope.setDefaultAction != nil)
        #expect(autoState.popover?.scope.resetDefaultAction != nil)
        if case .idle(let anchor) = autoState.mode {
            #expect(anchor.effortLabel == "Auto")
        } else {
            Issue.record("Expected idle anchor")
        }

        // Reset restores High default.
        let reset = ComposerModelAnchorState.resolve(pickedAuto.resettingToDefault())
        #expect(reset.popover?.effortSection.selectedEffort == ReasoningEffort.high)
        #expect(reset.popover?.scope.isOverridden == false)

        // Promoting Auto saves nil as the new default effort.
        let promoted = pickedAuto.settingAsDefault()
        #expect(promoted.savedEffort == nil)
        let promotedState = ComposerModelAnchorState.resolve(promoted.input)
        #expect(promotedState.popover?.effortSection.selectedEffort == nil)
        #expect(promotedState.popover?.scope.isOverridden == false)
    }
}
