import AVFoundation
import Foundation
import HermesKit
import Observation
import os
#if os(iOS)
import UIKit
#endif

/// Per-profile live voice settings read from `GET /api/config?profile=` (`voice.*` section) and
/// updated through `PUT /api/config?profile=`.
struct LiveVoiceConfig: Equatable {
    var voiceChatMode: String = "auto"
    var greeting: Bool = true
    var gptAuth: String = "auto"
    var gptVoice: String = VoiceLiveEngine.gptLive.defaultVoice
    var grokAuth: String = "auto"
    var grokVoice: String = VoiceLiveEngine.grokLive.defaultVoice
    var geminiModel: String = VoiceLiveEngine.geminiLive.defaultModel
    var geminiVoice: String = VoiceLiveEngine.geminiLive.defaultVoice
    var geminiTurnDetection: String = "balanced"
    var geminiGoogleSearch: Bool = false
    var elevenLabsModel: String = VoiceLiveEngine.elevenLabsLive.defaultModel
    var elevenLabsVoice: String = VoiceLiveEngine.elevenLabsLive.defaultVoice

    init() {}

    init(json: JSONValue?, status: VoiceLiveStatus?) {
        let listsEngines = status?.listsEngines ?? true
        let rawMode = (json?["voice_chat_mode"]?.stringValue ?? status?.selected ?? status?.mode ?? (listsEngines ? "auto" : VoiceLiveEngine.gptLive.rawValue))
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if listsEngines {
            voiceChatMode = rawMode
        } else {
            voiceChatMode = rawMode == "chained" ? "chained" : VoiceLiveEngine.gptLive.rawValue
        }
        greeting = json?["greeting"]?.boolValue ?? status?.greeting ?? true
        gptAuth = listsEngines
            ? (json?["gpt_live"]?["auth"]?.stringValue ?? status?.engines[.gptLive]?.auth ?? "auto")
            : "api_key"
        gptVoice = json?["gpt_live"]?["voice"]?.stringValue ?? status?.engines[.gptLive]?.voice ?? VoiceLiveEngine.gptLive.defaultVoice
        grokAuth = json?["grok_live"]?["auth"]?.stringValue ?? status?.engines[.grokLive]?.auth ?? "auto"
        grokVoice = json?["grok_live"]?["voice"]?.stringValue ?? status?.engines[.grokLive]?.voice ?? VoiceLiveEngine.grokLive.defaultVoice
        geminiModel = json?["gemini_live"]?["model"]?.stringValue ?? status?.engines[.geminiLive]?.model ?? VoiceLiveEngine.geminiLive.defaultModel
        geminiVoice = json?["gemini_live"]?["voice"]?.stringValue ?? status?.engines[.geminiLive]?.voice ?? VoiceLiveEngine.geminiLive.defaultVoice
        geminiTurnDetection = json?["gemini_live"]?["turn_detection"]?.stringValue ?? "balanced"
        geminiGoogleSearch = json?["gemini_live"]?["google_search"]?.boolValue ?? false
        elevenLabsModel = json?["elevenlabs_live"]?["model"]?.stringValue ?? status?.engines[.elevenLabsLive]?.model ?? VoiceLiveEngine.elevenLabsLive.defaultModel
        elevenLabsVoice = json?["elevenlabs_live"]?["voice"]?.stringValue ?? status?.engines[.elevenLabsLive]?.voice ?? VoiceLiveEngine.elevenLabsLive.defaultVoice
    }

    func auth(for engine: VoiceLiveEngine) -> String {
        switch engine {
        case .gptLive: gptAuth
        case .grokLive: grokAuth
        case .geminiLive, .elevenLabsLive: "api_key"
        }
    }

    func voice(for engine: VoiceLiveEngine) -> String {
        switch engine {
        case .gptLive: gptVoice
        case .grokLive: grokVoice
        case .geminiLive: geminiVoice
        case .elevenLabsLive: elevenLabsVoice
        }
    }

    func model(for engine: VoiceLiveEngine) -> String {
        switch engine {
        case .gptLive: VoiceLiveEngine.gptLive.defaultModel
        case .grokLive: VoiceLiveEngine.grokLive.defaultModel
        case .geminiLive: geminiModel
        case .elevenLabsLive: elevenLabsModel
        }
    }
}

/// One live voice engine's status, credential line and setup actions, shared by Voice Settings
/// (`liveEngineRow`) and Settings → Setup (`setupRowLiveEngine`).
struct LiveEngineInfo: Identifiable, Equatable {
    let engine: VoiceLiveEngine
    let state: SetupStatus.State
    /// "Runs on ChatGPT sign-in" / "Needs: Sign in with xAI or add an xAI API key" / "Replace OPENAI_API_KEY".
    let summaryLine: String
    /// Full detail sentence shown on the engine page and Setup check row.
    let detail: String?
    let rejectedKey: String?
    let runsOnNous: Bool
    let hasSubscription: Bool
    let hasAPIKey: Bool
    let usesChatGPTVoices: Bool
    /// True when the gateway supports provider OAuth sign-in for this engine (Hermes 1.0.3+,
    /// `listsEngines == true`). Legacy key-only gateways accept only an OpenAI API key.
    let supportsSignIn: Bool
    /// True when the gateway exposes per-engine `voice.<engine>.auth` ("Runs On") choices.
    let supportsAuthChoice: Bool
    let auth: String
    let voice: String
    let model: String
    let steps: [SetupStep]

    var id: String { engine.rawValue }
}

extension VoiceLiveEngine {
    var primaryEnvKey: String {
        VoiceProviders.live(self).keys.first ?? "OPENAI_API_KEY"
    }

    var signInProvider: String? {
        VoiceProviders.live(self).signIn
    }

    var signInButtonTitle: String? {
        switch self {
        case .gptLive: String(localized: "Sign In with ChatGPT…")
        case .grokLive: String(localized: "Sign In with xAI…")
        case .geminiLive, .elevenLabsLive: nil
        }
    }

    var addKeyButtonTitle: String {
        switch self {
        case .gptLive: String(localized: "Add OpenAI Key…")
        case .grokLive: String(localized: "Add xAI Key…")
        case .geminiLive: String(localized: "Add Gemini Key…")
        case .elevenLabsLive: String(localized: "Add ElevenLabs Key…")
        }
    }

    var signInCLICommand: String? {
        switch self {
        case .gptLive: "auth add openai-codex"
        case .grokLive: "auth add xai-oauth"
        case .geminiLive, .elevenLabsLive: nil
        }
    }
}

/// What voice has on a gateway and its Bots (`docs/voice.md` §6.1), as setup statuses for
/// Settings → Voice & Audio, Edit Bot → Voice and the Setup hub (`docs/setup.md`). One per gateway.
///
/// It reads `GET /api/config?profile=`, `GET /api/env?profile=` (key names only),
/// `GET /api/audio/voice-live/status`, `GET /api/audio/voice-config` (its verdicts, never its keys)
/// and `GET /api/providers/oauth` (which sign-ins it has), and remembers when Talk or Listen had to fall back to the
/// device's voice. It never changes the gateway by itself: keys and voices change only when the
/// person saves them in the app.
@MainActor
@Observable
final class VoiceSetup {
    /// An in-progress device-code OAuth sign-in (`openai-codex` or `xai-oauth`) shown in a sheet
    /// so the person can copy `userCode` before opening a verification page that doesn't prefill it.
    struct ActiveDeviceSignIn: Equatable, Identifiable {
        let id: String
        let provider: String
        let profile: String?
        let title: String
        let userCode: String
        let verificationURL: URL
        let needsManualCode: Bool
        let expiresAt: Date
        var isExpired: Bool = false
    }

    /// The gateway's own profile.
    private(set) var setupStatuses: [SetupStatus] = VoiceSetup.checking(profile: nil)
    private(set) var facts: VoiceFacts?
    /// Bots' statuses and facts, by profile, once checked.
    private(set) var botStatuses: [String: [SetupStatus]] = [:]
    private(set) var botFacts: [String: VoiceFacts] = [:]
    /// Per-profile server live-voice config (`voice.*`), keyed by profile ("" for gateway default).
    private(set) var liveConfigs: [String: LiveVoiceConfig] = [:]
    /// Per-profile Gemini Live model list (`GET /api/audio/voice-live/gemini/models`).
    private(set) var geminiModelsByProfile: [String: GeminiLiveModels] = [:]
    /// Per-profile Gemini Live model read error (502/503/network), cleared on successful read.
    private(set) var geminiModelsErrors: [String: String] = [:]
    /// Per-profile live status read error (non-404: 500/502/503/network), cleared on successful read.
    private(set) var liveStatusErrors: [String: String] = [:]
    /// Profiles whose gateway answered HTTP 404 on `/api/audio/voice-live/status` (older Hermes).
    private(set) var liveStatusRouteMissing: Set<String> = []
    /// Per-profile observed `/release` support from `POST session` (`release_id`) or `/release` 404.
    private(set) var liveReleaseSupportByProfile: [String: Bool] = [:]
    /// OAuth provider currently signing in from Voice Settings or Setup (`openai-codex` / `xai-oauth`).
    private(set) var signingInProvider: String?
    /// Active device-code OAuth prompt (code + Copy + Open Sign-In Page + expiry).
    private(set) var activeDeviceSignIn: ActiveDeviceSignIn?
    /// A fix that didn't take, for an alert (`docs/errors.md` §9.4).
    var fixError: Problem?
    /// Counts the provider keys saved here, so a voice page reads again what the gateway hands
    /// out (previews, ElevenLabs' voices) after a key it lacked is saved.
    private(set) var keysSaved = 0
    @ObservationIgnored private var checkedAt: Date?
    @ObservationIgnored private weak var workspace: BotWorkspace?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    /// When the gateway's voice last failed, by profile ("" for the gateway's own).
    @ObservationIgnored private var failures: [String: String] = [:]
    /// When the gateway last couldn't transcribe a call, by profile.
    @ObservationIgnored private var transcriptionFailures: [String: String] = [:]
    /// Structured 502 `api_key_rejected` seen at live call start, keyed by `(profile, engine)`.
    /// Preserved across automatic reads; cleared on explicit Check Again (including Setup's main
    /// Check Again / pull-to-refresh) or matching key/sign-in repair.
    @ObservationIgnored private var rejectionStore = LiveKeyRejectionStore()

    private static var all: [UUID: VoiceSetup] = [:]
    static let logger = Logger(subsystem: "co.caffeinatedcode.hermes", category: "audio")

    /// The gateway's voice setup.
    static func of(_ workspace: BotWorkspace) -> VoiceSetup {
        if let known = all[workspace.id] { return known }
        let setup = VoiceSetup(workspace: workspace)
        all[workspace.id] = setup
        return setup
    }

    private init(workspace: BotWorkspace) {
        self.workspace = workspace
    }

    /// "iPhone", "iPad" or "Mac", for "this iPhone's voice".
    static var device: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
        #else
        "Mac"
        #endif
    }

    /// This device, for the voice problems' "this iPad" (HermesKit can't tell an iPad itself).
    static var deviceKind: ClientApp.Device {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #else
        .mac
        #endif
    }

    func statuses(for profile: String?) -> [SetupStatus] {
        guard let profile, profile != gatewayProfile else { return setupStatuses }
        return botStatuses[profile] ?? Self.checking(profile: profile)
    }

    /// One status, for a feature's note ("talk", "listen", "messages").
    func status(_ feature: String, profile: String?) -> SetupStatus? {
        let id = VoiceSetupRules.id(feature, profile: profile == gatewayProfile ? nil : profile)
        return statuses(for: profile).first { $0.id == id }
    }

    /// Whether the gateway speaks in its own voice for `profile`, if known.
    func gatewaySpeaks(profile: String?) -> Bool? {
        guard let profile, profile != gatewayProfile else { return facts?.gatewaySpeaks }
        return botFacts[profile]?.gatewaySpeaks
    }

    /// Checks when nothing was checked in the last ten minutes (a chat or call opening).
    func checkIfStale(profile: String?) async {
        let bot = profile == gatewayProfile ? nil : profile
        if let checkedAt, Date.now.timeIntervalSince(checkedAt) < 600, bot == nil || botStatuses[bot!] != nil { return }
        checkedAt = .now
        await check(profile: nil)
        if let bot { await check(profile: bot) }
    }

    /// Asks the gateway again: its own profile, and the Bots already shown.
    /// Automatic reads preserve rejected-key state; explicit Check Again (`userInitiated: true`)
    /// clears stale rejected-key markers before re-reading.
    func checkSetup(userInitiated: Bool = false) async {
        checkedAt = .now
        rejectionStore.prepareForCheck(profile: nil, engine: nil, userInitiated: userInitiated)
        // Check Again starts a "Hey Hermes" that failed again, as its own Try Again does.
        if HeyHermes.shared.problem != nil { HeyHermes.shared.update(workspace: workspace, retry: true) }
        await check(profile: nil)
        for profile in botStatuses.keys { await check(profile: profile) }
    }

    /// Explicit Check Again tap on a specific profile/engine: clears the relevant rejected-key
    /// marker(s) before re-reading.
    func recheck(profile: String?, engine: VoiceLiveEngine? = nil) async {
        let key = profileKey(for: profile)
        rejectionStore.prepareForCheck(profile: key, engine: engine, userInitiated: true)
        await check(profile: profile)
    }

    /// Current pinned destination `(workspaceID, effectiveProfile, backendIdentity)` for `profile`,
    /// captured when opening a key sheet so `BotWorkspace.update` cannot retarget a pending save.
    func destination(for profile: String?) -> VoiceKeyDestination? {
        guard let workspace else { return nil }
        return VoiceKeyDestination(
            workspaceID: workspace.bot.id,
            profile: profile ?? gatewayProfile,
            backendIdentity: workspace.bot.backend?.url.absoluteString ?? ""
        )
    }

    var isBackendConnected: Bool {
        workspace?.roster?.isConnected ?? false
    }

    func check(profile: String?) async {
        let bot = profile == gatewayProfile ? nil : profile
        let result = await read(profile: bot)
        if let bot {
            botStatuses[bot] = result
        } else {
            setupStatuses = result
        }
    }

    func facts(for profile: String?) -> VoiceFacts? {
        guard let profile, profile != gatewayProfile else { return facts }
        return botFacts[profile]
    }

    func liveStatus(for profile: String?) -> VoiceLiveStatus? {
        facts(for: profile)?.live
    }

    func liveStatusError(for profile: String?) -> String? {
        liveStatusErrors[profileKey(for: profile)]
    }

    func isLiveRouteMissing(for profile: String?) -> Bool {
        liveStatusRouteMissing.contains(profileKey(for: profile))
    }

    func liveReleaseSupport(for profile: String?) -> Bool? {
        liveReleaseSupportByProfile[profileKey(for: profile)]
    }

    func liveConfig(for profile: String?) -> LiveVoiceConfig {
        liveConfigs[profileKey(for: profile)] ?? LiveVoiceConfig()
    }

    func geminiModels(for profile: String?) -> GeminiLiveModels? {
        geminiModelsByProfile[profileKey(for: profile)]
    }

    func geminiModelsError(for profile: String?) -> String? {
        geminiModelsErrors[profileKey(for: profile)]
    }

    /// Records whether a real live session observed `/release` support (`release_id` returned on
    /// `POST session` vs absent on a Nous session or HTTP 404 from `POST release`).
    func noteLiveReleaseSupport(_ supported: Bool, profile: String?) {
        let key = profileKey(for: profile)
        guard liveReleaseSupportByProfile[key] != supported else { return }
        liveReleaseSupportByProfile[key] = supported
        Task { await check(profile: profile) }
    }

    /// Structured 502 `api_key_rejected` at start: marks that `(profile, engine)` Partly set up
    /// with its key name and Replace guidance until the key is saved or explicitly rechecked.
    func noteLiveKeyRejected(_ error: APIKeyRejected, engine: VoiceLiveEngine, profile: String?) {
        let key = profileKey(for: profile)
        rejectionStore.record(error, profile: key, engine: engine)
        Task { await check(profile: profile) }
    }

    private func profileKey(for profile: String?) -> String {
        (profile == gatewayProfile ? nil : profile) ?? ""
    }

    /// Writes a `voice.*` config key per profile via `PUT /api/config` (Hermes's `config.set` only
    /// accepts `voice.voice_chat_mode` and refuses all other `voice.*` keys with 4001), then re-reads status.
    /// True when the gateway took the change; otherwise `fixError` says why.
    @discardableResult
    func setVoiceConfig(key: String, value: JSONValue, profile: String?) async -> Bool {
        guard let roster = workspace?.roster, roster.isConnected else {
            fixError = changeProblem(nil)
            return false
        }
        guard let partial = VoiceConfigPatch.partial(key: key, value: value) else {
            fixError = changeProblem(BackendClient.Failure.http(400, String(localized: "Unsupported voice setting: \(key)")))
            return false
        }
        let asked = profile ?? gatewayProfile
        do {
            try await roster.backendClient.updateConfig(partial, profile: asked)
            if let workspaceID = workspace?.id {
                LiveVoiceGrantStore.shared.noteCredentialOrConfigChanged(workspaceID: workspaceID)
            }
            await check(profile: profile)
            return true
        } catch {
            Self.logger.error("voice PUT /api/config failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            fixError = changeProblem(error)
            return false
        }
    }

    @discardableResult
    func setVoiceChatMode(_ mode: String, profile: String?) async -> Bool {
        await setVoiceConfig(key: "voice.voice_chat_mode", value: .string(mode), profile: profile)
    }

    func setEngineAuth(_ engine: VoiceLiveEngine, auth: String, profile: String?) async {
        await setVoiceConfig(key: "voice.\(engine.configSection).auth", value: .string(auth), profile: profile)
    }

    @discardableResult
    func setEngineVoice(_ engine: VoiceLiveEngine, voice: String, profile: String?) async -> Bool {
        await setVoiceConfig(key: "voice.\(engine.configSection).voice", value: .string(voice), profile: profile)
    }

    func setEngineModel(_ engine: VoiceLiveEngine, model: String, profile: String?) async {
        await setVoiceConfig(key: "voice.\(engine.configSection).model", value: .string(model), profile: profile)
    }

    func setGeminiTurnDetection(_ value: String, profile: String?) async {
        await setVoiceConfig(key: "voice.gemini_live.turn_detection", value: .string(value), profile: profile)
    }

    func setGeminiGoogleSearch(_ enabled: Bool, profile: String?) async {
        await setVoiceConfig(key: "voice.gemini_live.google_search", value: .bool(enabled), profile: profile)
    }

    /// Starts in-app provider sign-in (`openai-codex` or `xai-oauth`) reusing
    /// `BotRoster.startProviderSignIn` and `BrowserSignIn`. Publishes `activeDeviceSignIn` so a
    /// verification page that requires manual entry always shows the code with Copy before opening.
    func signIn(provider: String, profile: String?) async {
        guard signingInProvider == nil else { return }
        guard let roster = workspace?.roster, roster.isConnected else {
            fixError = changeProblem(nil)
            return
        }
        signingInProvider = provider
        let asked = profile ?? gatewayProfile
        let title: String = provider == "openai-codex"
            ? String(localized: "Sign In with ChatGPT")
            : String(localized: "Sign In with xAI")
        let engineForProvider: VoiceLiveEngine? = provider == "openai-codex" ? .gptLive : (provider == "xai-oauth" ? .grokLive : nil)
        do {
            let flow = try await roster.startProviderSignIn(provider: provider, profile: asked)
            guard WebLink.isWeb(flow.url) else {
                signingInProvider = nil
                fixError = changeProblem(BackendClient.Failure.http(400, String(localized: "The gateway returned an invalid sign-in link.")))
                return
            }
            let code = flow.userCode.trimmingCharacters(in: .whitespacesAndNewlines)
            let prefilled = code.isEmpty || flow.url.absoluteString.contains(code)
            let deadline = Date.now.addingTimeInterval(TimeInterval(flow.expiresIn ?? 600))
            activeDeviceSignIn = ActiveDeviceSignIn(
                id: flow.sessionID,
                provider: provider,
                profile: profile,
                title: title,
                userCode: code,
                verificationURL: flow.url,
                needsManualCode: !prefilled,
                expiresAt: deadline,
                isExpired: false
            )
            // When the verification URL already prefills the code, open the browser right away;
            // otherwise let the person copy the code from the sheet before opening the page.
            if prefilled {
                openActiveSignInBrowser()
            }
            let pollTask = Task { [weak self] in
                var keepExpiredSheet = false
                defer {
                    self?.signingInProvider = nil
                    if !keepExpiredSheet {
                        self?.activeDeviceSignIn = nil
                    }
                    self?.signInTask = nil
                    BrowserSignIn.shared.cancel()
                }
                while !Task.isCancelled {
                    guard let self else { return }
                    if Date.now >= deadline {
                        keepExpiredSheet = true
                        self.markActiveSignInExpired()
                        return
                    }
                    try? await Task.sleep(for: .seconds(max(flow.interval, 1)))
                    guard !Task.isCancelled else { return }
                    if Date.now >= deadline {
                        keepExpiredSheet = true
                        self.markActiveSignInExpired()
                        return
                    }
                    do {
                        let status = try await roster.pollProviderSignIn(provider: provider, sessionID: flow.sessionID, profile: asked)
                        if status == "approved" {
                            if let workspaceID = self.workspace?.id {
                                LiveVoiceGrantStore.shared.noteCredentialOrConfigChanged(workspaceID: workspaceID)
                            }
                            let key = self.profileKey(for: profile)
                            if let engineForProvider {
                                self.rejectionStore.clearAfterRepair(profile: key, engine: engineForProvider)
                            }
                            await self.check(profile: profile)
                            return
                        }
                        if status == "expired" {
                            keepExpiredSheet = true
                            self.markActiveSignInExpired()
                            return
                        }
                        if status != "pending" {
                            self.fixError = self.changeProblem(BackendClient.Failure.http(
                                400, String(localized: "The sign-in didn’t finish (\(status)).")
                            ))
                            return
                        }
                    } catch {
                        if Date.now >= deadline {
                            keepExpiredSheet = true
                            self.markActiveSignInExpired()
                            return
                        }
                        Self.logger.error("voice oauth poll failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
                        self.fixError = self.changeProblem(error)
                        return
                    }
                }
            }
            signInTask = pollTask
            await pollTask.value
        } catch {
            signingInProvider = nil
            activeDeviceSignIn = nil
            Self.logger.error("voice oauth sign-in failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            fixError = changeProblem(error)
        }
    }

    func markActiveSignInExpired() {
        guard var current = activeDeviceSignIn else { return }
        current.isExpired = true
        activeDeviceSignIn = current
        BrowserSignIn.shared.cancel()
    }

    func checkActiveSignInExpiry(now: Date = .now) {
        guard let current = activeDeviceSignIn, !current.isExpired, now >= current.expiresAt else { return }
        signInTask?.cancel()
        signInTask = nil
        signingInProvider = nil
        markActiveSignInExpired()
    }

    func restartSignIn(_ expired: ActiveDeviceSignIn) async {
        cancelSignIn()
        await signIn(provider: expired.provider, profile: expired.profile)
    }

    func openActiveSignInBrowser() {
        guard let url = activeDeviceSignIn?.verificationURL else { return }
        Task { @MainActor in _ = await BrowserSignIn.shared.open(url) }
    }

    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        activeDeviceSignIn = nil
        signingInProvider = nil
        BrowserSignIn.shared.cancel()
    }

    /// Explicit prerequisite state for the Live Voice engine list so disconnected Bot Mode, HTTP
    /// 404 or a failed status read never produce four spurious "Needs credentials" rows.
    func liveEnginesState(for profile: String?) -> VoiceLiveEnginesState {
        let key = profileKey(for: profile)
        return VoiceLiveEnginesState.resolve(
            botModeConnected: workspace?.roster?.isConnected == true,
            live: facts(for: profile)?.live,
            routeMissing: liveStatusRouteMissing.contains(key),
            statusError: liveStatusErrors[key]
        )
    }

    /// Per-engine rows in Auto order (plus ElevenLabs) for Voice Settings and Settings → Setup.
    /// Empty whenever live voice status is unavailable (use `liveEnginesState(for:)` to render
    /// the prerequisite / retry / update guidance instead of bogus credential rows).
    func liveEngineInfos(for profile: String?) -> [LiveEngineInfo] {
        let bot = profile == gatewayProfile ? nil : profile
        let key = bot ?? ""
        let state = liveEnginesState(for: profile)
        let engines = state.listedEngines
        guard !engines.isEmpty, let facts = facts(for: profile), let live = facts.live else { return [] }
        let config = liveConfigs[key] ?? LiveVoiceConfig()
        let gemini = geminiModelsByProfile[key]
        let geminiErr = geminiModelsErrors[key]
        return engines.map { engine in
            Self.engineInfo(
                engine: engine,
                live: live,
                row: live.engines[engine],
                keysSet: facts.keysSet,
                config: config,
                rejected: rejectionStore.rejection(profile: key, engine: engine),
                geminiModels: engine == .geminiLive ? gemini : nil,
                geminiModelsError: engine == .geminiLive ? geminiErr : nil,
                profile: bot
            )
        }
    }

    private static func engineInfo(
        engine: VoiceLiveEngine,
        live: VoiceLiveStatus,
        row: VoiceLiveStatus.Engine?,
        keysSet: Set<String>,
        config: LiveVoiceConfig,
        rejected: APIKeyRejected?,
        geminiModels: GeminiLiveModels?,
        geminiModelsError: String?,
        profile: String?
    ) -> LiveEngineInfo {
        let listsEngines = live.listsEngines
        let legacyAccess: VoiceSetupRules.LegacyGPTLiveAccess? = (!listsEngines && engine == .gptLive)
            ? VoiceSetupRules.legacyGPTLiveAccess(live: live, keysSet: keysSet)
            : nil
        let auth = listsEngines ? (row?.auth ?? config.auth(for: engine)) : "api_key"
        let voice = row?.voice ?? config.voice(for: engine)
        let model = row?.model ?? config.model(for: engine)
        let hasSub = listsEngines && (row?.hasSubscription ?? false)
        let hasKey: Bool = if let legacyAccess {
            legacyAccess == .readyAPIKey
        } else {
            row?.hasAPIKey ?? false
        }
        let runsOnNous = listsEngines && (row?.runsOnNous ?? false)
        let usesChatGPT = listsEngines && engine == .gptLive && (auth == "subscription" || (auth == "auto" && hasSub))
        let supportsSignIn = listsEngines && engine.signInProvider != nil
        let supportsAuthChoice = listsEngines && (engine == .gptLive || engine == .grokLive)
        let steps = manualSteps(for: engine, rejectedKey: rejected?.key, profile: profile, listsEngines: listsEngines)

        if let rejected {
            let keyName = rejected.key ?? engine.primaryEnvKey
            return LiveEngineInfo(
                engine: engine, state: .limited,
                summaryLine: String(localized: "Replace \(keyName)"),
                detail: rejected.message, rejectedKey: keyName,
                runsOnNous: runsOnNous, hasSubscription: hasSub, hasAPIKey: hasKey,
                usesChatGPTVoices: usesChatGPT,
                supportsSignIn: supportsSignIn, supportsAuthChoice: supportsAuthChoice,
                auth: auth, voice: voice, model: model, steps: steps
            )
        }
        if engine == .geminiLive, let geminiModelsError {
            return LiveEngineInfo(
                engine: engine, state: .limited,
                summaryLine: String(localized: "Couldn’t load Gemini models"),
                detail: geminiModelsError,
                rejectedKey: nil, runsOnNous: false, hasSubscription: false, hasAPIKey: hasKey,
                usesChatGPTVoices: false,
                supportsSignIn: false, supportsAuthChoice: false,
                auth: auth, voice: voice, model: model, steps: steps
            )
        }
        if engine == .geminiLive, geminiModels?.isEmpty == true {
            return LiveEngineInfo(
                engine: engine, state: .limited,
                summaryLine: String(localized: "Key reaches no live model"),
                detail: String(localized: "The Gemini key reaches no live model. Check the key’s Google project or replace GEMINI_API_KEY."),
                rejectedKey: nil, runsOnNous: false, hasSubscription: false, hasAPIKey: hasKey,
                usesChatGPTVoices: false,
                supportsSignIn: false, supportsAuthChoice: false,
                auth: auth, voice: voice, model: model, steps: steps
            )
        }
        if legacyAccess == .unverifiedChained {
            return LiveEngineInfo(
                engine: engine, state: .unknown,
                summaryLine: String(localized: "Switch Mode to GPT-Live to check access"),
                detail: String(localized: "This Hermes version doesn’t report GPT-Live key readiness while Mode is Hermes Voice. Switch Mode to GPT-Live or add an OpenAI API key."),
                rejectedKey: nil, runsOnNous: false, hasSubscription: false, hasAPIKey: false,
                usesChatGPTVoices: false,
                supportsSignIn: false, supportsAuthChoice: false,
                auth: auth, voice: voice, model: model, steps: steps
            )
        }
        let isReady = legacyAccess == .readyAPIKey || (legacyAccess == nil && row?.available == true)
        if isReady {
            if runsOnNous {
                return LiveEngineInfo(
                    engine: engine, state: .limited,
                    summaryLine: String(localized: "Runs on Nous credits (billed per second)"),
                    detail: String(localized: "Calls run on your Nous credits, billed per second. Sign in with ChatGPT or add an OpenAI key to use your own account."),
                    rejectedKey: nil, runsOnNous: true, hasSubscription: hasSub, hasAPIKey: hasKey,
                    usesChatGPTVoices: false,
                    supportsSignIn: supportsSignIn, supportsAuthChoice: supportsAuthChoice,
                    auth: auth, voice: voice, model: model, steps: steps
                )
            }
            let source = listsEngines
                ? (row?.source ?? defaultSourceName(for: engine, auth: auth, hasSub: hasSub))
                : defaultSourceName(for: engine, auth: "api_key", hasSub: false)
            return LiveEngineInfo(
                engine: engine, state: .ready,
                summaryLine: String(localized: "Runs on \(source)"),
                detail: nil, rejectedKey: nil,
                runsOnNous: false, hasSubscription: hasSub, hasAPIKey: hasKey,
                usesChatGPTVoices: usesChatGPT,
                supportsSignIn: supportsSignIn, supportsAuthChoice: supportsAuthChoice,
                auth: auth, voice: voice, model: model, steps: steps
            )
        }
        let needs = needsLine(for: engine, listsEngines: listsEngines)
        return LiveEngineInfo(
            engine: engine, state: .notSetUp,
            summaryLine: needs,
            detail: row?.reason ?? needs, rejectedKey: nil,
            runsOnNous: false, hasSubscription: hasSub, hasAPIKey: hasKey,
            usesChatGPTVoices: usesChatGPT,
            supportsSignIn: supportsSignIn, supportsAuthChoice: supportsAuthChoice,
            auth: auth, voice: voice, model: model, steps: steps
        )
    }

    private static func defaultSourceName(for engine: VoiceLiveEngine, auth: String, hasSub: Bool) -> String {
        switch engine {
        case .gptLive:
            if auth == "subscription" || (auth == "auto" && hasSub) { return String(localized: "ChatGPT sign-in") }
            if auth == "nous" { return String(localized: "Nous credits") }
            return String(localized: "OpenAI API key")
        case .grokLive:
            if auth == "subscription" || (auth == "auto" && hasSub) { return String(localized: "SuperGrok / X Premium+ sign-in") }
            return String(localized: "xAI API key")
        case .geminiLive:
            return String(localized: "Gemini API key")
        case .elevenLabsLive:
            return String(localized: "ElevenLabs API key")
        }
    }

    private static func needsLine(for engine: VoiceLiveEngine, listsEngines: Bool) -> String {
        switch engine {
        case .gptLive:
            listsEngines
                ? String(localized: "Needs: ChatGPT sign-in or OpenAI API key")
                : String(localized: "Needs: OpenAI API key")
        case .grokLive: String(localized: "Needs: xAI sign-in or xAI API key")
        case .geminiLive: String(localized: "Needs: Gemini API key")
        case .elevenLabsLive: String(localized: "Needs: ElevenLabs API key")
        }
    }

    private static func manualSteps(for engine: VoiceLiveEngine, rejectedKey: String?, profile: String?, listsEngines: Bool) -> [SetupStep] {
        func cmd(_ text: String) -> String {
            profile.map { "hermes -p \($0) \(text)" } ?? "hermes \(text)"
        }
        if let rejectedKey {
            return [SetupStep(String(localized: "On the gateway’s computer, replace the key:"),
                              command: cmd("config set \(rejectedKey) <your key>"))]
        }
        var steps: [SetupStep] = []
        if listsEngines, let signIn = engine.signInCLICommand, let plan = engine.plan {
            steps.append(SetupStep(String(localized: "Sign in with \(plan):"), command: cmd(signIn)))
        }
        let addPrompt = steps.isEmpty
            ? String(localized: "Add an \(engine.vendor) API key:")
            : String(localized: "Or add a \(engine.vendor) API key:")
        steps.append(SetupStep(addPrompt,
                               command: cmd("config set \(engine.primaryEnvKey) <your key>")))
        return steps
    }

    private static var microphoneAllowed: Bool? {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: true
        case .denied: false
        default: nil
        }
    }

    /// Talk or Listen fell back to the device's voice: the setup says why until it works again.
    func noteSpeechFailure(_ message: String, profile: String?) {
        let key = profile ?? ""
        guard failures[key] != message else { return }
        failures[key] = message
        Task { await check(profile: profile) }
    }

    /// A voice, provider or speed for `profile` was just saved: the fallback noted before was for
    /// the old one, so it's dropped and the setup is read again.
    func voiceChanged(profile: String?) async {
        let bot = profile == gatewayProfile ? nil : profile
        failures[bot ?? ""] = nil
        failures[profile ?? ""] = nil
        await check(profile: profile)
    }

    /// Talk had to transcribe on the device: the setup says why until it works again.
    func noteTranscriptionFailure(_ message: String, profile: String?) {
        let key = profile ?? ""
        guard transcriptionFailures[key] != message else { return }
        transcriptionFailures[key] = message
        Task { await check(profile: profile) }
    }

    /// Whether Talk's words can come from the gateway for `profile`, if known.
    func gatewayTranscribes(profile: String?) -> Bool? {
        guard let profile, profile != gatewayProfile else { return facts?.gatewayTranscribes }
        return botFacts[profile]?.gatewayTranscribes
    }

    /// Live transcription on (`stt.streaming: true`, `PUT /api/config`), on the person's tap.
    func turnOnLiveTranscription(profile: String?) async {
        guard let backend = workspace?.roster?.backendClient else {
            fixError = changeProblem(nil)
            return
        }
        do {
            try await backend.updateConfig(.object(["stt": .object(["streaming": .bool(true)])]), profile: profile == gatewayProfile ? nil : profile)
            transcriptionFailures[profile ?? ""] = nil
        } catch {
            Self.logger.error("turning on live transcription failed: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            fixError = changeProblem(error)
        }
        await check(profile: profile)
    }

    /// Hey Hermes' Turn On: the gateway's wake word on (`wake.start` with `persist`, which sets
    /// `wake_word.enabled`), on the person's tap.
    func turnOnWakeWord() async {
        guard let workspace else { return }
        await HeyHermes.shared.turnOnOnGateway(workspace: workspace)
        await check(profile: nil)
    }

    /// Saves a provider key for `profile` (`profile ?? gatewayProfile`, matching `read` and
    /// `PUT /api/config`). Verifies `pinnedDestination` still matches the live workspace/profile/backend
    /// so `BotWorkspace.update` cannot retarget Save while the sheet is open, and validates env
    /// names and dotted `voice.<section>.api_key` paths strictly against `engine`.
    func saveKey(
        _ name: String,
        value: String,
        profile: String?,
        engine: VoiceLiveEngine? = nil,
        pinnedDestination: VoiceKeyDestination? = nil
    ) async throws {
        guard let roster = workspace?.roster, roster.isConnected else { throw NotConnected() }
        let current = destination(for: profile)
        let verdict = VoiceKeyValidation.validate(
            keyName: name,
            engine: engine,
            pinned: pinnedDestination,
            current: current
        )
        let effectiveProfile: String? = if let pinned = pinnedDestination {
            pinned.profile.isEmpty ? nil : pinned.profile
        } else {
            profile ?? gatewayProfile
        }
        switch verdict {
        case .refused(let reason):
            throw BackendClient.Failure.http(400, reason)
        case .saveConfigPath:
            guard let partial = VoiceConfigPatch.partial(key: name, value: .string(value)) else {
                throw BackendClient.Failure.http(400, String(localized: "Unsupported config key path: \(name)"))
            }
            try await roster.backendClient.updateConfig(partial, profile: effectiveProfile)
        case .saveEnv:
            try await roster.backendClient.setEnv(key: name, value: value, profile: effectiveProfile)
        }
        if let workspaceID = workspace?.id {
            LiveVoiceGrantStore.shared.noteCredentialOrConfigChanged(workspaceID: workspaceID)
        }
        let key = profileKey(for: profile)
        failures[key] = nil
        transcriptionFailures[key] = nil
        rejectionStore.clearAfterRepair(profile: key, keyName: name, engine: engine)
        keysSaved += 1
        await check(profile: profile)
    }

    /// Why a change didn't take (`docs/errors.md` §9.4): no Bot Mode, the gateway down (nothing
    /// was sent), or Hermes's own reason. `error` is nil, or `NotConnected`, when nothing was sent
    /// because Bot Mode isn't connected.
    func changeProblem(_ error: (any Error)?) -> Problem {
        guard let workspace, let roster = workspace.roster, workspace.bot.backend != nil else { return .settingNoBotMode() }
        let context = problemContext
        guard let error, !(error is NotConnected) else {
            // Bot Mode is set up: what stopped it says why, otherwise the gateway is down.
            switch roster.stop {
            case .refused?: return .settingNoBotMode(cause: Problem.of(BackendClient.Failure.signInRequired, in: context))
            case .tokenWithheld?: return .settingNoBotMode(cause: Problem.of(BackendClient.Failure.tokenNotFound, in: context))
            case .wrongServer?: return .settingNoBotMode(cause: Problem.of(BackendClient.Failure.notHermes, in: context))
            case nil: return .settingOffline(gateway: workspace.bot.name)
            }
        }
        if Problem.of(error, in: context).family == .connection { return .settingOffline(gateway: workspace.bot.name) }
        return .settingRefused(error, in: context)
    }

    /// Where Bot Mode's errors come from, so their causes name the gateway.
    private var problemContext: Problem.Context {
        guard let workspace, let backend = workspace.bot.backend else { return Problem.Context(place: .backend, device: Self.deviceKind) }
        return Problem.Context(backend.url, place: .backend, name: workspace.bot.name, device: Self.deviceKind)
    }

    /// Nothing was sent: Bot Mode isn't connected.
    struct NotConnected: Error {}

    // MARK: Internals

    private var gatewayProfile: String? { workspace?.bot.profileName }

    private static func checking(profile: String?) -> [SetupStatus] {
        var features = [("talk", String(localized: "Talk")), ("listen", String(localized: "Listen")), ("messages", String(localized: "Voice messages"))]
        if TalkPreferences.transcribeOn == .gateway { features.append(("transcription", String(localized: "Transcribe on the gateway"))) }
        if profile == nil, TalkPreferences.heyHermes { features.append(("wake", String(localized: "Hey Hermes"))) }
        return features.map { SetupStatus.checking(id: VoiceSetupRules.id($0.0, profile: profile), title: $0.1) }
    }

    private func clearLiveState(for key: String) {
        liveConfigs[key] = nil
        geminiModelsByProfile[key] = nil
        geminiModelsErrors[key] = nil
        liveStatusErrors[key] = nil
        liveStatusRouteMissing.remove(key)
        if key.isEmpty { facts = nil } else { botFacts[key] = nil }
    }

    private func read(profile: String?) async -> [SetupStatus] {
        let key = profile ?? ""
        guard let roster = workspace?.roster else {
            clearLiveState(for: key)
            return Self.unknown(profile: profile, reason: String(localized: "Turn on Bot Mode for this gateway to see what voice it has."))
        }
        guard roster.isConnected else {
            clearLiveState(for: key)
            return Self.unknown(profile: profile, reason: String(localized: "Can't reach the gateway. Talk and Listen use this \(Self.device)'s voice until it's back."))
        }
        let backend = roster.backendClient
        let asked = profile ?? gatewayProfile
        do {
            async let config = backend.config(profile: asked)
            async let keys = backend.envKeysSet(profile: asked)
            async let clientConfig = backend.voiceConfig(profile: asked)
            async let signIns = backend.signedInProviders(profile: asked)
            let (settings, keysSet) = try await (config, keys)

            // Read live status without swallowing errors: distinguish 404 (older Hermes) from
            // temporary 500/502/503/network failures so Setup never wrongly recommends updating.
            var realtime: VoiceLiveStatus?
            var liveError: String?
            do {
                realtime = try await backend.voiceLiveStatus(profile: asked)
                liveStatusErrors[key] = nil
                liveStatusRouteMissing.remove(key)
            } catch BackendClient.Failure.http(404, _) {
                realtime = nil
                liveStatusErrors[key] = nil
                liveStatusRouteMissing.insert(key)
            } catch {
                realtime = nil
                liveStatusRouteMissing.remove(key)
                let message = Self.readableVoiceError(error, context: problemContext)
                liveError = message
                liveStatusErrors[key] = message
            }

            // Its verdicts and whether it transcribes live: the keys voice-config carries aren't read.
            let verdicts = try? await clientConfig
            let streams = verdicts?.stt.streaming ?? false
            let provider = settings["tts"]?["provider"]?.stringValue?.lowercased() ?? "edge"
            let voiceKey = BotVoiceModel.providers.first { $0.id == provider }?.voiceKey
            var facts = VoiceFacts(
                speechProvider: provider,
                speechVoice: voiceKey.flatMap { settings["tts"]?[provider]?[$0]?.stringValue },
                transcriptionProvider: settings["stt"]?["provider"]?.stringValue?.lowercased() ?? "local",
                realtimeVoice: settings["voice"]?["gpt_live"]?["voice"]?.stringValue ?? VoiceLiveEngine.gptLive.defaultVoice,
                keysSet: keysSet,
                realtimeAvailable: realtime?.isLive ?? false,
                realtimeReason: realtime?.reason,
                lastSpeechFailure: failures[profile ?? ""],
                wantsLiveTranscription: TalkPreferences.transcribeOn == .gateway,
                liveTranscriptionOn: settings["stt"]?["streaming"]?.boolValue ?? false,
                liveTranscriptionAvailable: streams,
                lastTranscriptionFailure: transcriptionFailures[profile ?? ""]
            )
            // What the gateway can do without a key: credentials it hands out or manages, and
            // sign-ins (xAI Grok), so it never asks for a key it doesn't need.
            facts.speechVerdict = verdicts?.tts.verdict
            facts.transcriptionVerdict = verdicts?.stt.verdict
            facts.signedIn = (try? await signIns) ?? []
            facts.live = realtime
            facts.liveStatusError = liveError
            facts.liveReleaseSupported = liveReleaseSupportByProfile[key]
            facts.botModeConnected = true
            facts.microphoneAllowed = Self.microphoneAllowed
            if let activeEngine = realtime?.engine {
                facts.liveKeyRejected = rejectionStore.rejection(profile: key, engine: activeEngine)
            }
            if realtime?.listsEngines == true {
                do {
                    let models = try await backend.geminiLiveModels(profile: asked)
                    geminiModelsByProfile[key] = models
                    geminiModelsErrors[key] = nil
                    facts.geminiModels = models
                } catch BackendClient.Failure.http(404, _) {
                    geminiModelsByProfile[key] = nil
                    geminiModelsErrors[key] = nil
                } catch {
                    geminiModelsByProfile[key] = nil
                    let message = Self.readableVoiceError(error, context: problemContext)
                    geminiModelsErrors[key] = message
                    facts.geminiModelsError = message
                }
            } else {
                geminiModelsByProfile[key] = nil
                geminiModelsErrors[key] = nil
            }
            liveConfigs[key] = LiveVoiceConfig(json: settings["voice"], status: realtime)
            // Hey Hermes: one detector per gateway, asked over the socket when it's on.
            if profile == nil, TalkPreferences.heyHermes {
                facts.wantsWake = true
                facts.wakePause = HeyHermes.shared.pauseReason
                if case .failed(let cause) = HeyHermes.shared.state { facts.wakeFailure = cause }
                let params: [String: JSONValue] = ["surface": .string("gui"), "client_capture": .bool(true)]
                do {
                    facts.wake = WakeState(status: try await roster.request("wake.status", params, timeout: .seconds(20)))
                } catch where !Problem.isMissingMethod(error) {
                    facts.wakeReadFailure = Problem.shortCause(of: Problem.of(error, in: problemContext))
                } catch {}
            }
            if let profile { botFacts[profile] = facts } else { self.facts = facts }
            return Self.consolidatedStatuses(facts, device: Self.device, profile: profile)
        } catch {
            clearLiveState(for: key)
            Self.logger.error("voice setup: \((error as NSError).domain, privacy: .public) \((error as NSError).code)")
            // Only a missing method blames the version (`docs/errors.md` §9.4).
            guard Problem.isMissingMethod(error) else {
                let cause = Problem.shortCause(of: Problem.of(error, in: problemContext))
                return Self.unknown(profile: profile, reason: String(localized: "Couldn't read the gateway's voice. \(cause)"))
            }
            return Self.unknown(profile: profile, reason: String(localized: "This gateway didn't say what voice it has. It may need a newer Hermes Agent."), update: true)
        }
    }

    private static func readableVoiceError(_ error: any Error, context: Problem.Context) -> String {
        switch VoiceLiveError.classify(error) {
        case .apiKeyRejected(let message, _)?,
             .missingCredential(let message)?,
             .refused(let message)?,
             .badRequest(let message)?:
            return message
        default:
            if case BackendClient.Failure.http(_, let message?) = error, !message.isEmpty {
                return message
            }
            return Problem.shortCause(of: Problem.of(error, in: context))
        }
    }

    /// Folds `VoiceSetupRules`'s live call status into the single `voice.talk` row (`setupLiveVoice`,
    /// `docs/setup.md` §4.16): "Auto · GPT-Live, 2 of 4 engines" without a separate `voice.call` row.
    private static func consolidatedStatuses(_ facts: VoiceFacts, device: String, profile: String?) -> [SetupStatus] {
        var statuses = VoiceSetupRules.statuses(facts, device: device, profile: profile)
        let callID = VoiceSetupRules.id("call", profile: profile)
        let talkID = VoiceSetupRules.id("talk", profile: profile)
        guard let callIndex = statuses.firstIndex(where: { $0.id == callID }),
              let talkIndex = statuses.firstIndex(where: { $0.id == talkID }) else {
            return statuses
        }
        let call = statuses.remove(at: callIndex)
        guard let live = facts.live else {
            // Live status read failed with a real error (not 404): surface `.unknown` with error.
            statuses[talkIndex] = SetupStatus(
                id: talkID,
                state: call.state,
                title: String(localized: "Talk"),
                detail: call.detail,
                fallback: call.fallback,
                fix: call.fix,
                steps: call.steps,
                docs: call.docs
            )
            return statuses
        }
        let readyCount = VoiceLiveEngine.allCases.filter { live.engines[$0]?.available == true }.count
        let modeSummary: String = {
            if live.selected == "chained" || (live.engine == nil && live.available) {
                return String(localized: "Hermes Voice")
            }
            if live.selected == "auto" {
                if let engine = live.engine, live.available {
                    return live.listsEngines
                        ? String(localized: "Auto · \(engine.title), \(readyCount) of \(VoiceLiveEngine.allCases.count) engines")
                        : String(localized: "Auto · \(engine.title)")
                }
                return String(localized: "Auto · none ready")
            }
            if let engine = live.engine {
                return live.listsEngines
                    ? String(localized: "\(engine.title), \(readyCount) of \(VoiceLiveEngine.allCases.count) engines")
                    : String(localized: "\(engine.title) · \((live.voice ?? engine.defaultVoice).capitalized)")
            }
            return call.detail ?? String(localized: "Hermes Voice")
        }()
        let talkState: SetupStatus.State = call.state == .notSetUp && facts.microphoneAllowed != false && facts.botModeConnected
            ? .limited : call.state
        statuses[talkIndex] = SetupStatus(
            id: talkID,
            state: talkState,
            title: String(localized: "Talk"),
            detail: call.state == .ready ? modeSummary : (call.detail ?? modeSummary),
            fallback: call.fallback,
            fix: call.fix,
            steps: call.steps,
            docs: call.docs
        )
        return statuses
    }

    private static func unknown(profile: String?, reason: String, update: Bool = false) -> [SetupStatus] {
        checking(profile: profile).map { status in
            var unknown = SetupStatus.unknown(id: status.id, title: status.title, reason: reason, docs: VoiceSetupRules.talkDocs)
            if update { unknown.steps = [.updateHermes, .restartGateway] }
            return unknown
        }
    }
}

extension BotWorkspace {
    /// Talk, Listen and voice messages on this gateway: Voice & Audio and Settings → Setup.
    var voiceSetup: VoiceSetup { VoiceSetup.of(self) }
}
