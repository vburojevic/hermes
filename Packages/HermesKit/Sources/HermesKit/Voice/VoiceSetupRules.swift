import Foundation

extension VoiceFacts {
    /// The engines a call can't start on, whatever the gateway says of them.
    public var enginesThatCantStart: Set<VoiceLiveEngine> {
        VoiceSetupRules.enginesThatCantStart(rejected: liveKeysRejected.keys, geminiModels: geminiModels)
    }
}

/// Talk, Listen and voice messages as setup statuses (`docs/voice.md` §6.1, `docs/setup.md`):
/// what each uses on this gateway or Bot, what it falls back to and why, and how to set it up.
public enum VoiceSetupRules {
    public static let talkDocs = URL(string: "https://hermes-agent.nousresearch.com/docs/user-guide/features/voice-mode")!
    public static let speechDocs = URL(string: "https://hermes-agent.nousresearch.com/docs/user-guide/features/tts")!

    /// - Parameters:
    ///   - device: "iPhone", "iPad" or "Mac", for "this iPhone's voice".
    ///   - profile: a Bot's profile, or `nil` for the gateway's own (its ids get "@profile", its
    ///     commands `hermes -p profile`).
    public static func statuses(_ facts: VoiceFacts, device: String, profile: String? = nil) -> [SetupStatus] {
        var statuses = [talk(facts, device: device, profile: profile), listen(facts, device: device, profile: profile),
                        messages(facts, device: device, profile: profile)]
        // Hermes with live voice status (or a failed live status read): which engine a call mounts.
        if facts.live != nil || facts.liveStatusError != nil { statuses.insert(liveCall(facts, device: device, profile: profile), at: 1) }
        // Only for someone who chose it: the device transcribes otherwise, and that needs nothing.
        if facts.wantsLiveTranscription { statuses.append(transcription(facts, device: device, profile: profile)) }
        // One detector per gateway: shown with the gateway's own voice, not each Bot's.
        if facts.wantsWake, profile == nil { statuses.append(wake(facts, device: device)) }
        return statuses
    }

    /// Engines the gateway calls available whose calls are known to fail: their key was refused, or
    /// Gemini's key reaches no live model. A model list that couldn't be read proves nothing.
    public static func enginesThatCantStart(rejected: some Sequence<VoiceLiveEngine>,
                                            geminiModels: GeminiLiveModels?) -> Set<VoiceLiveEngine> {
        var engines = Set(rejected)
        if geminiModels?.isEmpty == true { engines.insert(.geminiLive) }
        return engines
    }

    /// `statuses` with the live call folded into the one Talk row (`setupLiveVoice`,
    /// `docs/setup.md` §4.16): "Auto · GPT-Live, 2 of 4 engines" without a separate `voice.call`.
    public static func consolidatedStatuses(_ facts: VoiceFacts, device: String, profile: String? = nil) -> [SetupStatus] {
        var statuses = statuses(facts, device: device, profile: profile)
        let callID = id("call", profile: profile)
        let talkID = id("talk", profile: profile)
        guard let callIndex = statuses.firstIndex(where: { $0.id == callID }) else { return statuses }
        let call = statuses.remove(at: callIndex)
        guard let talkIndex = statuses.firstIndex(where: { $0.id == talkID }) else { return statuses }
        var state = call.state
        var detail = call.detail
        // Without a live status its read failed, and Talk says why.
        if let live = facts.live {
            // Hermes Voice stands in for an engine that isn't set up, so Talk still works.
            if state == .notSetUp, facts.microphoneAllowed != false, facts.botModeConnected { state = .limited }
            if state == .ready || detail == nil { detail = modeSummary(live, facts: facts) ?? detail }
        }
        statuses[talkIndex] = SetupStatus(id: talkID, state: state, title: String(localized: "Talk"), detail: detail,
                                          fallback: call.fallback, fix: call.fix, steps: call.steps, docs: call.docs)
        return statuses
    }

    /// The mode and the engine that answers, with how many can: "Auto · Grok Voice, 2 of 4 engines".
    private static func modeSummary(_ live: VoiceLiveStatus, facts: VoiceFacts) -> String? {
        if live.selected == VoiceCallPlan.hermesVoiceMode || (live.engine == nil && live.available) {
            return String(localized: "Hermes Voice")
        }
        let ready = VoiceCallPlan.readyEngines(live: live, cantStart: facts.enginesThatCantStart)
        let count = VoiceLiveEngine.allCases.count
        if live.selected == VoiceCallPlan.autoMode {
            guard let engine = VoiceCallPlan.autoEngine(live, ready: ready) else { return String(localized: "Auto · none ready") }
            return live.listsEngines
                ? String(localized: "Auto · \(engine.title), \(ready.count) of \(count) engines")
                : String(localized: "Auto · \(engine.title)")
        }
        guard let engine = live.engine else { return nil }
        return live.listsEngines
            ? String(localized: "\(engine.title), \(ready.count) of \(count) engines")
            : String(localized: "\(engine.title) · \((live.voice ?? engine.defaultVoice).capitalized)")
    }

    /// What every voice status id starts with.
    public static let prefix = "voice."

    public static func id(_ feature: String, profile: String?) -> String {
        profile.map { "\(prefix)\(feature)@\($0)" } ?? "\(prefix)\(feature)"
    }

    static func command(_ text: String, profile: String?) -> String {
        profile.map { "hermes -p \($0) \(text)" } ?? "hermes \(text)"
    }

    static func speechName(_ facts: VoiceFacts) -> String {
        let provider = VoiceProviders.speech(facts.speechProvider).title
        guard let voice = facts.speechVoice, !voice.isEmpty else { return provider }
        return "\(provider) · \(voice)"
    }

    /// Why the gateway can't speak, in a sentence's second half.
    static func speechProblem(_ facts: VoiceFacts) -> String? {
        if let key = facts.missingSpeechKey {
            return String(localized: "\(VoiceProviders.speech(facts.speechProvider).title) needs \(key) on the gateway")
        }
        return facts.lastSpeechFailure
    }

    static func speechSteps(_ facts: VoiceFacts, profile: String?) -> [SetupStep] {
        var steps: [SetupStep] = []
        if let key = facts.missingSpeechKey {
            steps.append(SetupStep(String(localized: "On the gateway's computer, add the key:"), command: command("config set \(key) <your key>", profile: profile)))
        }
        steps.append(SetupStep(String(localized: "Or use Edge, which needs no key:"), command: command("config set tts.provider edge", profile: profile)))
        return steps
    }

    /// Plain-language clause describing where Hermes Voice transcribes, matching
    /// `TalkSession.startHermesVoice`: on-device when "This <device>" is chosen, streaming to the
    /// gateway when "The Gateway" is chosen and ready, falling back to the device when unavailable,
    /// and never promising local processing while gateway availability is unknown.
    public static func hermesVoiceTranscriptionClause(
        wantsGatewayTranscription: Bool,
        gatewayTranscribes: Bool?,
        device: String
    ) -> String {
        guard wantsGatewayTranscription else {
            return String(localized: "transcribes on this \(device)")
        }
        switch gatewayTranscribes {
        case true?:
            return String(localized: "streams to the gateway to transcribe (Transcribe on)")
        case false?:
            return String(localized: "transcribes on this \(device) until gateway transcription is ready")
        case nil:
            return String(localized: "transcribes using your Transcribe on setting (on the gateway when available)")
        }
    }

    static func talk(_ facts: VoiceFacts, device: String, profile: String?) -> SetupStatus {
        let id = id("talk", profile: profile)
        let title = String(localized: "Talk")
        let realtimeVoice = facts.realtimeVoice.capitalized
        if facts.realtimeAvailable {
            return SetupStatus(id: id, state: .ready, title: title, detail: String(localized: "Realtime · \(realtimeVoice)"))
        }
        let why = facts.realtimeReason.map { String(localized: "no Realtime here (\($0))") } ?? String(localized: "this gateway has no Realtime")
        var steps = [SetupStep(String(localized: "For Realtime, give the gateway an OpenAI key (Realtime is billed by OpenAI):"),
                               command: command("config set OPENAI_API_KEY <your key>", profile: profile))]
        if let problem = speechProblem(facts) {
            steps += speechSteps(facts, profile: profile)
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: String(localized: "Hermes Voice, in this \(device)'s voice"),
                fallback: String(localized: "Talk answers in this \(device)'s voice: \(problem), and \(why)."),
                fix: facts.missingSpeechKey == nil ? nil : SetupFix(title: String(localized: "Add Key…")),
                steps: steps, docs: talkDocs
            )
        }
        let transcribeClause = hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: facts.wantsLiveTranscription,
            gatewayTranscribes: facts.gatewayTranscribes,
            device: device
        )
        return SetupStatus(
            id: id, state: .limited, title: title,
            detail: String(localized: "Hermes Voice · \(speechName(facts))"),
            fallback: String(localized: "Talk uses Hermes Voice: \(why). It \(transcribeClause) and answers in the gateway's voice."),
            fix: SetupFix(title: String(localized: "Add OpenAI Key…")),
            steps: steps, docs: talkDocs
        )
    }

    /// A live voice call (`voice.call`, `docs/voice.md` §4): the engine the next call mounts and
    /// what it runs on. Needs the microphone and Bot Mode; without an engine that can start, Talk
    /// falls back to Hermes Voice.
    static func liveCall(_ facts: VoiceFacts, device: String, profile: String?) -> SetupStatus {
        let id = id("call", profile: profile)
        let title = String(localized: "Live voice call")
        let transcribeClause = hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: facts.wantsLiveTranscription,
            gatewayTranscribes: facts.gatewayTranscribes,
            device: device
        )
        let fallback = String(localized: "Talk uses Hermes Voice: it \(transcribeClause) and answers in the gateway's voice.")
        if facts.microphoneAllowed == false {
            return SetupStatus(
                id: id, state: .notSetUp, title: title, detail: String(localized: "The microphone is off for Hermes on this \(device)."),
                fix: .openSettings, docs: talkDocs)
        }
        guard facts.botModeConnected else {
            return SetupStatus(
                id: id, state: .notSetUp, title: title, detail: String(localized: "Live voice calls run through Bot Mode."),
                fallback: fallback, fix: .linkBotMode, docs: talkDocs)
        }
        guard let live = facts.live else {
            if let error = facts.liveStatusError {
                return SetupStatus.unknown(
                    id: id, title: title,
                    reason: String(localized: "Couldn't check live voice status: \(error)"),
                    docs: talkDocs)
            }
            return SetupStatus(
                id: id, state: .notSetUp, title: title, detail: String(localized: "Live voice calls run through Bot Mode."),
                fallback: fallback, fix: .linkBotMode, docs: talkDocs)
        }
        guard let engine = live.engine else {
            if live.selected == "chained" || (!live.listsEngines && live.mode == "chained") {
                return SetupStatus(id: id, state: .ready, title: title, detail: String(localized: "Off · Talk uses Hermes Voice"))
            }
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: live.reason ?? String(localized: "No live voice engine can start on this gateway."),
                fallback: fallback, steps: liveKeySteps(.gptLive, profile: profile, listsEngines: live.listsEngines), docs: talkDocs)
        }
        let row = live.engines[engine]
        let voice = (row?.voice ?? live.voice ?? engine.defaultVoice).capitalized
        guard live.available else {
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: live.reason ?? row?.reason ?? String(localized: "\(engine.title) can't start on this gateway."),
                fallback: fallback, fix: SetupFix(title: String(localized: "Add Key…")),
                steps: liveKeySteps(engine, profile: profile, listsEngines: live.listsEngines), docs: talkDocs)
        }
        // Auto walks past an engine that can't start, so the next one answers, not Hermes Voice.
        var standIn = fallback
        if live.selected == VoiceCallPlan.autoMode,
           let next = VoiceCallPlan.autoEngine(live, ready: VoiceCallPlan.readyEngines(live: live, cantStart: facts.enginesThatCantStart)),
           next != engine {
            standIn = String(localized: "Until that's fixed, Auto uses \(next.title) for calls.")
        }
        if let rejected = facts.liveKeyRejected {
            let key = rejected.key ?? VoiceProviders.live(engine).keys.first ?? "the key"
            return SetupStatus(
                id: id, state: .limited, title: title, detail: String(localized: "\(engine.vendor) rejected \(key)"),
                fallback: standIn, fix: SetupFix(title: String(localized: "Add Key…")),
                steps: [SetupStep(String(localized: "On the gateway's computer, replace the key:"),
                                  command: command("config set \(key) <your key>", profile: profile))],
                docs: talkDocs)
        }
        if engine == .geminiLive, let error = facts.geminiModelsError {
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: String(localized: "Couldn't read Gemini Live models: \(error)"),
                // The call asks for the configured model itself; only the list is missing.
                fallback: String(localized: "Talk still uses Gemini Live for calls."), docs: talkDocs)
        }
        if engine == .geminiLive, facts.geminiModels?.isEmpty == true {
            return SetupStatus(
                id: id, state: .limited, title: title, detail: String(localized: "The Gemini key reaches no Live model"),
                fallback: standIn, fix: SetupFix(title: String(localized: "Add Key…")),
                steps: [SetupStep(String(localized: "Check that the key's Google project has the Gemini API turned on, or use another key:"),
                                  command: command("config set GEMINI_API_KEY <your key>", profile: profile))],
                docs: talkDocs)
        }
        if row?.runsOnNous == true {
            var steps = liveKeySteps(engine, profile: profile, listsEngines: live.listsEngines)
            // Only claim Hermes can't release when pre-1.0.3 (no `engines`) or a Nous session /
            // `/release` call observed lack of release support (`GET status` never carries
            // `release_id`, so absence there does not prove v1.0.3 vs v1.0.4).
            let canRelease = live.supportsRelease || facts.liveReleaseSupported == true
            let cannotRelease = !canRelease && (!live.listsEngines || facts.liveReleaseSupported == false)
            if cannotRelease { steps += [.updateHermes, .restartGateway] }
            return SetupStatus(
                id: id, state: .limited, title: title, detail: String(localized: "\(engine.title) · \(voice) · Nous credits"),
                fallback: cannotRelease
                    ? String(localized: "Calls run on your Nous subscription's credits, billed per second, and this Hermes can't end a session when you hang up.")
                    : String(localized: "Calls run on your Nous subscription's credits, billed per second."),
                steps: steps, docs: talkDocs)
        }
        return SetupStatus(id: id, state: .ready, title: title, detail: String(localized: "\(engine.title) · \(voice)"))
    }

    /// GPT-Live credential readiness on a legacy gateway (`!listsEngines`, Hermes 0.21.6–1.0.2).
    /// When legacy `mode == "chained"`, top-level `available: true` only means Hermes Voice is
    /// available and never proves an OpenAI API key is set; claim readiness only from explicit
    /// `mode == "gpt-live"` availability or separate `/api/env` key evidence.
    public enum LegacyGPTLiveAccess: Sendable, Equatable {
        case readyAPIKey
        case missingAPIKey(reason: String?)
        case unverifiedChained
    }

    public static func legacyGPTLiveAccess(live: VoiceLiveStatus, keysSet: Set<String>) -> LegacyGPTLiveAccess {
        if live.mode == VoiceLiveEngine.gptLive.rawValue {
            return live.available ? .readyAPIKey : .missingAPIKey(reason: live.reason)
        }
        if VoiceProviders.live(.gptLive).keys.contains(where: { keysSet.contains($0) }) {
            return .readyAPIKey
        }
        return .unverifiedChained
    }

    /// How to give an engine what it runs on: its vendor's key, or its sign-in where the gateway
    /// supports provider sign-in (`listsEngines`). Legacy key-only gateways only accept an API key.
    static func liveKeySteps(_ engine: VoiceLiveEngine, profile: String?, listsEngines: Bool = true) -> [SetupStep] {
        let provider = VoiceProviders.live(engine)
        var steps: [SetupStep] = []
        if let key = provider.keys.first {
            steps.append(SetupStep(String(localized: "On the gateway's computer, add the \(engine.vendor) key:"),
                                   command: command("config set \(key) <your key>", profile: profile)))
        }
        if listsEngines, provider.signIn != nil, let plan = engine.plan {
            steps.append(SetupStep(String(localized: "Or sign in with \(plan):"), command: command("model", profile: profile)))
        }
        return steps
    }

    static func listen(_ facts: VoiceFacts, device: String, profile: String?) -> SetupStatus {
        let id = id("listen", profile: profile)
        let title = String(localized: "Listen")
        guard let problem = speechProblem(facts) else {
            return SetupStatus(id: id, state: .ready, title: title, detail: speechName(facts))
        }
        return SetupStatus(
            id: id, state: .limited, title: title,
            detail: String(localized: "In this \(device)'s voice"),
            fallback: String(localized: "Replies are read in this \(device)'s voice: \(problem)."),
            fix: SetupFix(title: facts.missingSpeechKey == nil ? String(localized: "Choose a Voice…") : String(localized: "Add Key…")),
            steps: speechSteps(facts, profile: profile), docs: speechDocs
        )
    }

    static func messages(_ facts: VoiceFacts, device: String, profile: String?) -> SetupStatus {
        let id = id("messages", profile: profile)
        let title = String(localized: "Voice messages")
        let gateway = VoiceProviders.transcription(facts.transcriptionProvider).title
        guard let key = facts.missingTranscriptionKey else {
            return SetupStatus(id: id, state: .ready, title: title,
                               detail: String(localized: "On this \(device), with \(gateway) on the gateway as a backup"))
        }
        return SetupStatus(
            id: id, state: .limited, title: title,
            detail: String(localized: "Transcribed on this \(device)"),
            fallback: String(localized: "When this \(device) hears no words, the gateway can't transcribe either: \(gateway) needs \(key)."),
            fix: SetupFix(title: String(localized: "Add Key…")),
            steps: [
                SetupStep(String(localized: "On the gateway's computer, add the key:"), command: command("config set \(key) <your key>", profile: profile)),
                SetupStep(String(localized: "Or transcribe on the gateway itself:"), command: command("config set stt.provider local", profile: profile)),
            ],
            docs: speechDocs
        )
    }

    /// Transcribe on: The gateway (`transcribe-stream`): Talk's words from the gateway's provider
    /// as you speak, or the device's when it can't.
    static func transcription(_ facts: VoiceFacts, device: String, profile: String?) -> SetupStatus {
        let id = id("transcription", profile: profile)
        let title = String(localized: "Transcribe on the gateway")
        let provider = VoiceProviders.transcription(facts.transcriptionProvider)
        if facts.gatewayTranscribes {
            return SetupStatus(id: id, state: .ready, title: title, detail: String(localized: "\(provider.title), as you speak"))
        }
        let turnOn = SetupStep(String(localized: "Turn on live transcription:"), command: command("config set stt.streaming true", profile: profile))
        var steps: [SetupStep] = []
        var fix: SetupFix?
        let why: String
        if !VoiceProviders.liveTranscription.contains(facts.transcriptionProvider) {
            why = String(localized: "\(provider.title) can't transcribe as you speak")
            steps = [
                SetupStep(String(localized: "Use a provider that can: OpenAI, xAI or ElevenLabs (they're paid):"),
                          command: command("config set stt.provider openai", profile: profile)),
                SetupStep(String(localized: "Give it its key:"), command: command("config set OPENAI_API_KEY <your key>", profile: profile)),
                turnOn,
            ]
        } else if let key = facts.missingLiveTranscriptionKey {
            // Signed in to xAI Grok: voice messages transcribe on the gateway, a call can't.
            why = facts.transcriptionUsesSignIn
                ? String(localized: "the \(provider.title) sign-in doesn't cover transcribing as you speak, which needs \(key) on the gateway")
                : String(localized: "\(provider.title) needs \(key) on the gateway")
            fix = SetupFix(title: String(localized: "Add Key…"))
            steps = [SetupStep(String(localized: "On the gateway's computer, add the key:"), command: command("config set \(key) <your key>", profile: profile))]
            if !facts.liveTranscriptionOn { steps.append(turnOn) }
        } else if !facts.liveTranscriptionOn {
            why = String(localized: "live transcription is off on the gateway")
            fix = SetupFix(title: String(localized: "Turn On"))
            steps = [turnOn]
        } else if let failure = facts.lastTranscriptionFailure {
            why = failure
        } else {
            why = String(localized: "the gateway didn't say it can transcribe as you speak")
            steps = [.updateHermes, .restartGateway]
        }
        return SetupStatus(
            id: id, state: .limited, title: title,
            detail: String(localized: "On this \(device) instead"),
            fallback: String(localized: "Talk transcribes on this \(device): \(why)."),
            fix: fix, steps: steps, docs: talkDocs
        )
    }

    /// Hey Hermes (`wake.*`, `docs/voice.md` §4.6): whether the gateway listens for it from this
    /// device, and if not, why.
    static func wake(_ facts: VoiceFacts, device: String) -> SetupStatus {
        let id = id("wake", profile: nil)
        let title = String(localized: "Hey Hermes")
        let fallback = String(localized: "Start a call with Talk instead.")
        guard let state = facts.wake else {
            // Only a missing method blames the version (`docs/errors.md` §9.4); any other failure
            // says what happened.
            if let failure = facts.wakeReadFailure {
                return .unknown(id: id, title: title, reason: String(localized: "Couldn't read whether the gateway listens for “Hey Hermes”. \(failure)"), docs: talkDocs)
            }
            return .unknown(id: id, title: title, reason: String(localized: "The gateway didn't say whether it can listen for “Hey Hermes”. It may need a newer Hermes Agent."), docs: talkDocs)
        }
        guard state.available else {
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: state.hint ?? String(localized: "The gateway has no wake word engine, or no voice to answer with."),
                fallback: fallback, steps: [.updateHermes, .restartGateway], docs: talkDocs
            )
        }
        if state.keptForOtherSurface {
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: String(localized: "The gateway keeps it for \(state.configuredSurface ?? "another app") (wake_word.surface)."),
                fallback: fallback,
                steps: [SetupStep(String(localized: "Let any app use it:"), command: command("config set wake_word.surface auto", profile: nil))],
                docs: talkDocs
            )
        }
        if state.heldElsewhere {
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: String(localized: "Another device is listening for it"),
                fallback: String(localized: "The gateway listens for one device at a time: this \(device) takes over when that one stops.")
            )
        }
        if let pause = facts.wakePause {
            return SetupStatus(id: id, state: .limited, title: title, detail: pause, fallback: fallback)
        }
        // It's set up but didn't start here (`docs/errors.md` §9.4): the cause, then the same
        // Try Again its switch has, through Check Again.
        if let failure = facts.wakeFailure, state.enabled {
            return SetupStatus(
                id: id, state: .limited, title: title,
                detail: failure, fallback: fallback, docs: talkDocs)
        }
        guard state.enabled else {
            return SetupStatus(
                id: id, state: .notSetUp, title: title,
                detail: String(localized: "It's off on the gateway (wake_word.enabled)."),
                fallback: fallback, fix: SetupFix(title: String(localized: "Turn On")),
                steps: [SetupStep(String(localized: "Or on the gateway's computer:"), command: command("config set wake_word.enabled true", profile: nil))],
                docs: talkDocs
            )
        }
        let detail = state.capture == "local"
            ? String(localized: "The gateway's own microphone listens for “Hey Hermes”")
            : String(localized: "Listening for “Hey Hermes”")
        return SetupStatus(id: id, state: .ready, title: title, detail: detail)
    }
}

// MARK: - Live voice key pinning, rejection lifetime and prerequisite state

/// The exact destination a key-replacement or settings action was initiated for, so a live
/// `BotWorkspace.update` (changing gateway backend or profile while a sheet is open) can never
/// silently save a credential to the wrong destination.
public struct VoiceKeyDestination: Sendable, Equatable, Hashable {
    public var workspaceID: UUID
    /// Resolved profile name (`""` for the primary/default profile when none is configured).
    public var profile: String
    /// Canonical backend URL/identity string for the gateway at sheet open time.
    public var backendIdentity: String

    public init(workspaceID: UUID, profile: String?, backendIdentity: String) {
        self.workspaceID = workspaceID
        self.profile = profile ?? ""
        self.backendIdentity = backendIdentity
    }
}

/// Validates a live-voice or speech key save against its pinned destination and engine allowlist.
public enum VoiceKeyValidation {
    public enum Verdict: Sendable, Equatable {
        case saveEnv
        case saveConfigPath
        case refused(String)
    }

    /// Exact dotted config key path owned by `engine` (e.g., `voice.gpt_live.api_key`).
    public static func configKeyPath(for engine: VoiceLiveEngine) -> String {
        "voice.\(engine.configSection).api_key"
    }

    /// All allowed dotted config key paths across live engines.
    public static let allConfigKeyPaths: Set<String> = Set(VoiceLiveEngine.allCases.map(configKeyPath(for:)))

    /// All allowed speech/transcription/live environment variable names when no single live engine
    /// is targeted.
    public static let allVoiceEnvKeys: Set<String> = {
        var names: Set<String> = [
            "OPENAI_API_KEY", "VOICE_TOOLS_OPENAI_KEY", "XAI_API_KEY", "GEMINI_API_KEY",
            "GOOGLE_API_KEY", "GEMINI_LIVE_API_KEY", "ELEVENLABS_API_KEY", "GROQ_API_KEY",
            "MISTRAL_API_KEY", "DEEPGRAM_API_KEY",
        ]
        for engine in VoiceLiveEngine.allCases {
            names.formUnion(VoiceProviders.live(engine).keys)
        }
        for provider in ["openai", "elevenlabs", "xai", "groq", "mistral", "deepgram", "cartesia", "google", "gemini"] {
            names.formUnion(VoiceProviders.speech(provider).keys)
            names.formUnion(VoiceProviders.transcription(provider).keys)
        }
        return names
    }()

    /// Validates that (1) if a `pinned` destination was captured, it still matches `current`, and
    /// (2) `keyName` belongs strictly to `engine` when an engine is targeted (rejecting cross-engine
    /// config paths and foreign env var names).
    public static func validate(
        keyName: String,
        engine: VoiceLiveEngine?,
        pinned: VoiceKeyDestination?,
        current: VoiceKeyDestination?
    ) -> Verdict {
        if let pinned {
            guard let current, pinned == current else {
                return .refused(String(localized: "This gateway or Bot changed while the sheet was open. Close and reopen Keys to save to the right one."))
            }
        }
        if keyName.contains(".") {
            if let engine {
                guard keyName == configKeyPath(for: engine) else {
                    return .refused(String(localized: "\(keyName) doesn’t belong to \(engine.title)."))
                }
            } else {
                guard allConfigKeyPaths.contains(keyName) else {
                    return .refused(String(localized: "Unsupported config key path: \(keyName)"))
                }
            }
            return .saveConfigPath
        }
        let allowed = engine.map { Set(VoiceProviders.live($0).keys) } ?? allVoiceEnvKeys
        guard allowed.contains(keyName) else {
            return .refused(String(localized: "\(keyName) isn’t a supported key name for this engine."))
        }
        return .saveEnv
    }
}

/// Converts a dotted `voice.*` config path (such as `voice.gpt_live.voice` or
/// `voice.gpt_live.api_key`) into the nested JSON object that `PUT /api/config` deep-merges.
///
/// Hermes Agent's `config.set` only accepts `voice.voice_chat_mode` among `voice.*` keys and
/// refuses every other `voice.*` path with 4001 `invalid_params` (`gateway/session_tui_config.py`),
/// so live voice settings and dedicated `voice.<section>.api_key` writes go through `PUT /api/config`.
public enum VoiceConfigPatch {
    public static func partial(key: String, value: JSONValue) -> JSONValue? {
        let segments = key.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard segments.count >= 2, segments.first == "voice", segments.allSatisfy({ !$0.isEmpty }) else {
            return nil
        }
        return segments.reversed().reduce(value) { inner, segment in
            .object([segment: inner])
        }
    }
}

/// Tracks rejected live-voice API keys per `(profile, engine)`. Preserved across automatic
/// background refreshes, cleared on an explicit user-initiated recheck (including Setup's main
/// Check Again / pull-to-refresh) or when that engine's credential is repaired.
public struct LiveKeyRejectionStore: Sendable, Equatable {
    public struct Key: Sendable, Hashable {
        public var profile: String
        public var engine: VoiceLiveEngine

        public init(profile: String, engine: VoiceLiveEngine) {
            self.profile = profile
            self.engine = engine
        }
    }

    public private(set) var entries: [Key: APIKeyRejected] = [:]

    public init() {}

    public mutating func record(_ error: APIKeyRejected, profile: String, engine: VoiceLiveEngine) {
        entries[Key(profile: profile, engine: engine)] = error
    }

    public func rejection(profile: String, engine: VoiceLiveEngine) -> APIKeyRejected? {
        entries[Key(profile: profile, engine: engine)]
    }

    public func rejections(profile: String) -> [VoiceLiveEngine: APIKeyRejected] {
        Dictionary(uniqueKeysWithValues: entries.filter { $0.key.profile == profile }.map { ($0.key.engine, $0.value) })
    }

    /// Clears rejections only when `userInitiated == true` (explicit Check Again / pull-to-refresh);
    /// automatic status refreshes preserve every recorded rejection.
    public mutating func prepareForCheck(profile: String?, engine: VoiceLiveEngine? = nil, userInitiated: Bool) {
        guard userInitiated else { return }
        if let profile, let engine {
            entries.removeValue(forKey: Key(profile: profile, engine: engine))
        } else if let profile {
            for key in entries.keys where key.profile == profile {
                entries.removeValue(forKey: key)
            }
        } else {
            entries.removeAll()
        }
    }

    /// Clears rejection after saving a key, completing OAuth sign-in or connecting a call for `(profile, engine)`.
    public mutating func clearAfterRepair(profile: String, keyName: String? = nil, engine: VoiceLiveEngine? = nil) {
        if let engine {
            entries.removeValue(forKey: Key(profile: profile, engine: engine))
            return
        }
        guard let keyName else { return }
        for candidate in VoiceLiveEngine.allCases {
            let candidateKeys = Set(VoiceProviders.live(candidate).keys)
            if candidateKeys.contains(keyName) || VoiceKeyValidation.configKeyPath(for: candidate) == keyName {
                entries.removeValue(forKey: Key(profile: profile, engine: candidate))
            }
        }
    }
}

/// Explicit availability state for the Live Voice engine list so a failed status read, HTTP 404 or
/// disconnected Bot Mode never manufactures four spurious "Not set up / Needs credentials" rows.
public enum VoiceLiveEnginesState: Sendable, Equatable {
    case botModeDisconnected
    case routeMissing
    case failed(String)
    case loading
    case ready(listsEngines: Bool)

    public static func resolve(
        botModeConnected: Bool,
        live: VoiceLiveStatus?,
        routeMissing: Bool,
        statusError: String?
    ) -> VoiceLiveEnginesState {
        if !botModeConnected { return .botModeDisconnected }
        if let live { return .ready(listsEngines: live.listsEngines) }
        if routeMissing { return .routeMissing }
        if let statusError { return .failed(statusError) }
        return .loading
    }

    /// Engines to display rows for (empty whenever live status is unavailable).
    public var listedEngines: [VoiceLiveEngine] {
        switch self {
        case .ready(let listsEngines):
            listsEngines ? VoiceLiveEngine.allCases : [.gptLive]
        case .botModeDisconnected, .routeMissing, .failed, .loading:
            []
        }
    }
}
