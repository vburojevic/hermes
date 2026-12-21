import HermesKit
import HermesMarkdown
import SwiftUI

/// Settings → Voice & Audio (`voiceSettings`, `docs/voice.md` §6): how Talk, voice messages,
/// Listen and transcription behave on this device. Hermes's voice lives on the gateway.
struct VoiceSettingsView: View {
    let workspace: BotWorkspace?

    @AppStorage(TalkPreferences.Key.useHermesVoiceOnThisDevice) private var useHermesVoiceOnThisDevice = false
    @AppStorage(TalkPreferences.Key.pause) private var pause = Endpointer.Pause.normal.rawValue
    @AppStorage(TalkPreferences.Key.replies) private var replies = TalkPreferences.Replies.whenISpeak
    @AppStorage(TalkPreferences.Key.raiseToListen) private var raiseToListen = true
    @AppStorage(TalkPreferences.Key.studioMic) private var studioMic = true
    /// The speed the speed button also changes, so this follows a tap there and the reverse.
    @Bindable private var speed = ListenSpeedSetting.shared
    @AppStorage(TalkPreferences.Key.codeAndTables) private var codeAndTables = SpokenDetail.describe.rawValue
    @AppStorage(TalkPreferences.Key.language) private var language = ""
    @AppStorage(TalkPreferences.Key.transcribeOn) private var transcribeOn = TalkPreferences.TranscribeOn.device
    @AppStorage(TalkPreferences.Key.heyHermes) private var heyHermes = false
    @AppStorage(TalkPreferences.Key.sounds) private var sounds = true
    @AppStorage(TalkPreferences.Key.workingSound) private var workingSound = true
    @AppStorage(TalkPreferences.Key.endByVoice) private var endByVoice = true
    @State private var hermesVoice: BotVoiceModel?
    @State private var showsHermesVoice = false
    @State private var keyEntry: VoiceKeyEntry?
    @State private var openedTargetEngine: OpenedLiveEngine?

    private struct OpenedLiveEngine: Identifiable, Hashable {
        let profile: String?
        let engine: VoiceLiveEngine
        var id: String { "\(profile ?? ""):\(engine.rawValue)" }
    }

    var body: some View {
        let setup = workspace.map(VoiceSetup.of)
        Form {
            // What the gateway has, and how to set up what it hasn’t (`docs/voice.md` §6.1).
            if let setup {
                VoiceSetupSections(setup: setup, keyEntry: $keyEntry, onChooseVoice: hermesVoice.map { _ in { showsHermesVoice = true } })
                LiveVoiceSettingsSection(
                    setup: setup,
                    profile: nil,
                    voiceModel: hermesVoice,
                    useHermesVoiceOnThisDevice: $useHermesVoiceOnThisDevice
                )
            } else {
                Section {
                    Toggle("Use Hermes Voice on this device", isOn: $useHermesVoiceOnThisDevice)
                } header: {
                    Text("Live Voice")
                } footer: {
                    Text("Connect a gateway with Bot Mode to configure live voice engines. Talk uses Hermes Voice on this \(VoiceSetup.device).")
                }
            }

            Section {
                if let hermesVoice {
                    NavigationLink {
                        BotVoiceView(model: hermesVoice, showsLiveVoice: false)
                            .settingsPage(back: String(localized: "Voice & Audio"))
                    } label: {
                        LabeledContent("Hermes’s voice", value: hermesVoice.isLoading ? "" : hermesVoice.realtimeTitle)
                    }
                }
                Picker("Answer after a pause of", selection: $pause) {
                    Text("Short").tag(Endpointer.Pause.short.rawValue)
                    Text("Normal").tag(Endpointer.Pause.normal.rawValue)
                    Text("Long").tag(Endpointer.Pause.long.rawValue)
                }
            } header: {
                Text("Talk voice")
            } footer: {
                let clause = VoiceSetupRules.hermesVoiceTranscriptionClause(
                    wantsGatewayTranscription: transcribeOn == .gateway,
                    gatewayTranscribes: setup?.gatewayTranscribes(profile: nil),
                    device: VoiceSetup.device
                )
                Text("Hermes Voice \(clause) and answers in Hermes’s voice after a pause.")
            }

            // docs/voice.md §4.2 and §4.7.
            Section {
                Toggle("Working sound", isOn: $workingSound)
                    .disabled(!sounds)
                Toggle("End call by voice", isOn: $endByVoice)
            } header: {
                Text("During a call")
            } footer: {
                if sounds {
                    #if os(macOS)
                    Text("A quiet pulse while Hermes works on an answer, so a silence doesn’t sound like a dropped call. Realtime calls on the Mac stay quiet, so GPT-Live doesn’t hear it. Say “hang up” or “bye for now” to end a call.")
                    #else
                    Text("A quiet pulse while Hermes works on an answer, so a silence doesn’t sound like a dropped call. Say “hang up” or “bye for now” to end a call.")
                    #endif
                } else {
                    Text("The working sound needs Sounds and haptics. Say “hang up” or “bye for now” to end a call.")
                }
            }

            Section {
                Toggle("Hey Hermes", isOn: $heyHermes)
                    .onChange(of: heyHermes) {
                        HeyHermes.shared.update(workspace: workspace, retry: true)
                        guard let workspace else { return }
                        Task { await VoiceSetup.of(workspace).checkSetup() }
                    }
                if heyHermes {
                    WakeStatusLine(retry: { HeyHermes.shared.update(workspace: workspace, retry: true) })
                }
            } footer: {
                #if os(iOS)
                Text("Say “Hey Hermes” to start a call while this \(VoiceSetup.device) is charging and Hermes is open. The microphone streams to the gateway while it listens, and the gateway’s wake word engine hears the words; Hermes may install that engine the first time.")
                #else
                Text("Say “Hey Hermes” to start a call while Hermes is open. The microphone streams to the gateway while it listens, and the gateway’s wake word engine hears the words; Hermes may install that engine the first time.")
                #endif
            }

            Section("Voice Messages") {
                Picker("Voice replies", selection: $replies) {
                    ForEach(TalkPreferences.Replies.allCases) { choice in
                        Text(choice.title).tag(choice)
                    }
                }
                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .phone {
                    Toggle("Raise to Listen", isOn: $raiseToListen)
                }
                Toggle("AirPods studio-quality mic", isOn: $studioMic)
                #endif
            }

            Section("Listen") {
                Picker("Speed", selection: $speed.rate) {
                    ForEach(ListenSpeed.steps, id: \.self) { value in
                        Text(ListenSpeed.label(value)).tag(value)
                    }
                }
                Picker("Code and tables", selection: $codeAndTables) {
                    Text("Describe them").tag(SpokenDetail.describe.rawValue)
                    Text("Skip").tag(SpokenDetail.skip.rawValue)
                }
            }

            Section {
                Picker("Transcribe on", selection: $transcribeOn) {
                    Text("This \(VoiceSetup.device)").tag(TalkPreferences.TranscribeOn.device)
                    Text("The Gateway").tag(TalkPreferences.TranscribeOn.gateway)
                }
                .onChange(of: transcribeOn) {
                    // Its status shows only while the gateway is chosen.
                    guard let workspace else { return }
                    Task { await VoiceSetup.of(workspace).checkSetup() }
                }
                Picker("Language", selection: $language) {
                    Text("Device Language").tag("")
                    ForEach(languages, id: \.identifier) { locale in
                        Text(DictationLanguageMenu.name(locale)).tag(locale.identifier)
                    }
                }
            } header: {
                Text("Transcription")
            } footer: {
                if transcribeOn == .gateway {
                    Text("In a call, your voice goes to the gateway as you speak and its provider transcribes it, which may be paid. Voice messages and dictation transcribe on this device.")
                } else {
                    Text("Speech models download once per language and work offline. Nothing you say leaves this device until you send it.")
                }
            }

            Section {
                Toggle("Sounds and haptics", isOn: $sounds)
            } footer: {
                Text("A tone when Talk starts listening, sends and ends.")
            }
        }
        .formStyle(.grouped)
        .voiceSetup(workspace.map(VoiceSetup.of), profile: nil, keyEntry: $keyEntry)
        .navigationTitle("Voice & Audio")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationDestination(isPresented: $showsHermesVoice) {
            if let hermesVoice {
                BotVoiceView(model: hermesVoice, showsLiveVoice: false)
                    .settingsPage(back: String(localized: "Voice & Audio"))
            }
        }
        .navigationDestination(item: $openedTargetEngine) { target in
            if let setup {
                LiveVoiceEngineView(setup: setup, profile: target.profile, engine: target.engine, voiceModel: hermesVoice)
                    .settingsPage(back: String(localized: "Voice & Audio"))
            }
        }
        .task(id: workspace?.roster?.isConnected) {
            if UserDefaults.standard.object(forKey: TalkPreferences.Key.useHermesVoiceOnThisDevice) == nil,
               TalkPreferences.useHermesVoiceOnThisDevice {
                useHermesVoiceOnThisDevice = true
            }
            consumePendingVoiceTarget()
            if installed.isEmpty {
                installed = await SpeechInput.installedDictationLocales()
            }
            guard let roster = workspace?.roster, roster.isConnected else { return }
            let backend = roster.backendClient
            let profile = workspace?.bot.profileName
            let model = BotVoiceModel(backend: backend, profile: profile, title: "Hermes", setup: workspace.map(VoiceSetup.of))
            hermesVoice = model
            await model.load()
        }
        .onChange(of: TalkCenter.shared.pendingVoiceTarget) { _, _ in
            consumePendingVoiceTarget()
        }
    }

    private func consumePendingVoiceTarget() {
        guard let target = TalkCenter.shared.pendingVoiceTarget,
              let workspace, workspace.bot.id == target.workspaceID else { return }
        TalkCenter.shared.pendingVoiceTarget = nil
        if let key = target.replaceKey {
            keyEntry = VoiceKeyEntry(
                name: key,
                profile: target.profile,
                engine: target.engine,
                destination: target.destination
            )
        } else if let engine = target.engine {
            openedTargetEngine = OpenedLiveEngine(profile: target.profile, engine: engine)
        }
    }

    @State private var installed: [Locale] = []

    /// The installed languages, and the one picked even if it isn't installed yet.
    private var languages: [Locale] {
        var all = installed
        if !language.isEmpty, !all.contains(where: { $0.identifier == language }) { all.append(Locale(identifier: language)) }
        return all.sorted { DictationLanguageMenu.name($0) < DictationLanguageMenu.name($1) }
    }
}

/// Live Voice mode picker, per-device override and engine rows (`liveModeRow`, `liveEngineRow`,
/// `voiceSettings`, `ipadVoiceLive`, `macSettingsVoice`; `docs/voice.md` §6.2).
struct LiveVoiceSettingsSection: View {
    let setup: VoiceSetup
    let profile: String?
    let voiceModel: BotVoiceModel?
    @Binding var useHermesVoiceOnThisDevice: Bool
    var showsDeviceOverride: Bool = true
    var backTitle: String = String(localized: "Voice & Audio")
    @AppStorage(TalkPreferences.Key.transcribeOn) private var transcribeOn = TalkPreferences.TranscribeOn.device

    private var live: VoiceLiveStatus? { setup.liveStatus(for: profile) }
    private var config: LiveVoiceConfig { setup.liveConfig(for: profile) }
    private var infos: [LiveEngineInfo] { setup.liveEngineInfos(for: profile) }
    private var isLegacy: Bool { live?.listsEngines == false }

    private var modeBinding: Binding<String> {
        Binding(
            get: {
                if isLegacy {
                    return config.voiceChatMode == "chained" ? "chained" : VoiceLiveEngine.gptLive.rawValue
                }
                return config.voiceChatMode
            },
            set: { newMode in
                Task { await setup.setVoiceChatMode(newMode, profile: profile) }
            }
        )
    }

    private var autoTitle: String {
        guard let live else { return String(localized: "Auto") }
        if let engine = live.engine, live.available {
            return String(localized: "Auto · \(engine.title)")
        }
        return String(localized: "Auto · none ready")
    }

    var body: some View {
        Section {
            Picker("Mode", selection: modeBinding) {
                if !isLegacy {
                    Text(autoTitle).tag("auto")
                }
                Text("GPT-Live").tag(VoiceLiveEngine.gptLive.rawValue)
                if !isLegacy {
                    Text("Grok Voice").tag(VoiceLiveEngine.grokLive.rawValue)
                    Text("Gemini Live").tag(VoiceLiveEngine.geminiLive.rawValue)
                    Text("ElevenLabs").tag(VoiceLiveEngine.elevenLabsLive.rawValue)
                }
                Text("Hermes Voice").tag("chained")
            }
            .disabled(live == nil)
            .accessibilityIdentifier("voice.live.mode")

            if isLegacy {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update Hermes for more voices")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.primaryText)
                        Text("Hermes 1.0.3 or newer adds Grok Voice, Gemini Live, ElevenLabs and provider sign-in.")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                } icon: {
                    Image(systemName: "arrow.up.circle")
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityElement(children: .combine)
            }

            if showsDeviceOverride {
                Toggle("Use Hermes Voice on this device", isOn: $useHermesVoiceOnThisDevice)
                    .accessibilityIdentifier("voice.live.deviceOverride")
            }
        } header: {
            Text("Live Voice")
        } footer: {
            Text(privacyFooter)
        }

        Section("Engines") {
            switch setup.liveEnginesState(for: profile) {
            case .ready:
                ForEach(infos) { info in
                    NavigationLink {
                        LiveVoiceEngineView(setup: setup, profile: profile, engine: info.engine, voiceModel: voiceModel)
                            .settingsPage(back: backTitle)
                    } label: {
                        LiveEngineRowLabel(info: info)
                    }
                    .accessibilityIdentifier("voice.live.engine.\(info.engine.rawValue)")
                }
            case .botModeDisconnected:
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Connect Bot Mode to manage live engines")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.primaryText)
                        Text("Live voice calls run through Bot Mode. Talk uses Hermes Voice without it.")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                } icon: {
                    Image(systemName: "person.2")
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityIdentifier("voice.live.prereq.botMode")
            case .routeMissing:
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Update Hermes for live voice engines")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Theme.primaryText)
                        Text("This gateway didn’t answer live voice status. Update Hermes Agent and restart it.")
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                } icon: {
                    Image(systemName: "arrow.up.circle")
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityIdentifier("voice.live.prereq.update")
            case .failed(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Couldn’t check live voice engines")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Theme.primaryText)
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(Theme.warning)
                    }
                    Button("Check Again") {
                        Task { await setup.recheck(profile: profile) }
                    }
                }
                .accessibilityIdentifier("voice.live.prereq.failed")
            case .loading:
                HStack(spacing: 10) {
                    Spinner()
                    Text("Checking live voice engines…")
                        .foregroundStyle(Theme.secondaryText)
                }
                .accessibilityIdentifier("voice.live.prereq.loading")
            }
        }
    }

    private var privacyFooter: String {
        let transcribeClause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: transcribeOn == .gateway,
            gatewayTranscribes: setup.gatewayTranscribes(profile: profile),
            device: VoiceSetup.device
        )
        if useHermesVoiceOnThisDevice {
            return String(localized: "This \(VoiceSetup.device) uses Hermes Voice instead of the gateway’s live voice setting: it \(transcribeClause) and answers in Hermes’s voice.")
        }
        guard let live, live.isLive, let engine = live.engine else {
            if live?.selected == "chained" || (live?.listsEngines == false && live?.mode == "chained") {
                return String(localized: "Talk uses Hermes Voice: it \(transcribeClause) and answers in Hermes’s voice. Saved per profile on the gateway.")
            }
            return String(localized: "Talk uses Hermes Voice when no live engine is ready: it \(transcribeClause) and answers in Hermes’s voice.")
        }
        if !live.listsEngines {
            return String(localized: "Live calls send your voice to \(engine.vendor) with your \(engine.vendor) API key. Saved per profile on the gateway.")
        }
        let row = live.engines[engine]
        if row?.runsOnNous == true {
            return String(localized: "Live calls send your voice to \(engine.vendor) on your Nous credits (billed per second). Saved per profile on the gateway.")
        }
        if let source = row?.source, !source.isEmpty {
            return String(localized: "Live calls send your voice to \(engine.vendor) with your \(source). Saved per profile on the gateway.")
        }
        if row?.hasSubscription == true, let plan = engine.plan {
            return String(localized: "Live calls send your voice to \(engine.vendor) with your \(plan) sign-in. Saved per profile on the gateway.")
        }
        return String(localized: "Live calls send your voice to \(engine.vendor) with your \(engine.vendor) API key. Saved per profile on the gateway.")
    }
}

/// One live voice engine row (`liveEngineRow` / `liveEngineRowNotSetUp` / `liveEngineRowPartly`).
struct LiveEngineRowLabel: View {
    let info: LiveEngineInfo
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            Text(info.engine.title)
                .font(.body)
                .foregroundStyle(Theme.primaryText)
            Text(info.summaryLine)
                .font(.caption)
                .foregroundStyle(info.rejectedKey != nil ? Theme.warning : Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .foregroundStyle(Theme.secondaryText)
                        .accessibilityHidden(true)
                    content
                }
                SetupStateLabel(state: info.state)
            }
            .accessibilityElement(children: .combine)
        } else {
            HStack(spacing: 12) {
                Image(systemName: "waveform")
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                content
                Spacer(minLength: 8)
                SetupStateLabel(state: info.state)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// One live voice engine's settings page (`voiceLiveEngine`, `voiceLiveGemini`,
/// `voiceLiveElevenLabs`, `voiceLiveKeyRejected`, `ipadVoiceLiveEngine`, `macVoiceLiveEngine`).
struct LiveVoiceEngineView: View {
    let setup: VoiceSetup
    let profile: String?
    let engine: VoiceLiveEngine
    let voiceModel: BotVoiceModel?

    @State private var keyEntry: VoiceKeyEntry?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var info: LiveEngineInfo {
        setup.liveEngineInfos(for: profile).first { $0.engine == engine }
            ?? LiveEngineInfo(
                engine: engine, state: .notSetUp, summaryLine: "", detail: nil, rejectedKey: nil,
                runsOnNous: false, hasSubscription: false, hasAPIKey: false, usesChatGPTVoices: false,
                supportsSignIn: false, supportsAuthChoice: false,
                auth: "api_key", voice: engine.defaultVoice, model: engine.defaultModel, steps: []
            )
    }

    private var config: LiveVoiceConfig { setup.liveConfig(for: profile) }
    private var geminiModels: GeminiLiveModels? { setup.geminiModels(for: profile) }

    var body: some View {
        Form {
            statusSection
            if info.supportsAuthChoice {
                runsOnSection
            }
            voiceAndModelSection
            if engine == .geminiLive {
                geminiOptionsSection
            }
        }
        .formStyle(.grouped)
        .navigationTitle(engine.title)
        .voiceSetup(setup, profile: profile, keyEntry: $keyEntry, showsSignIn: true)
        .task {
            if engine == .elevenLabsLive {
                await voiceModel?.loadElevenLabsIfNeeded()
            }
        }
    }

    @ViewBuilder private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                SetupStateLabel(state: info.state)
                Text(info.detail ?? info.summaryLine)
                    .font(.subheadline)
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)

            if info.supportsSignIn, let provider = engine.signInProvider, let signInTitle = engine.signInButtonTitle {
                let busy = setup.signingInProvider == provider
                Button {
                    Task { await setup.signIn(provider: provider, profile: profile) }
                } label: {
                    HStack(spacing: 8) {
                        if busy { Spinner() }
                        Text(busy ? String(localized: "Signing In…") : signInTitle)
                            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
                    }
                }
                .disabled(setup.signingInProvider != nil)
            }

            let keyName = info.rejectedKey ?? engine.primaryEnvKey
            let keyTitle = info.rejectedKey != nil
                ? String(localized: "Replace \(keyName)…")
                : engine.addKeyButtonTitle
            Button {
                keyEntry = VoiceKeyEntry(
                    name: keyName,
                    profile: profile,
                    engine: engine,
                    destination: setup.destination(for: profile)
                )
            } label: {
                Text(keyTitle)
                    .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
            }

            if info.state != .ready {
                SetupSteps(steps: info.steps)
                    .padding(.vertical, 4)
            }
            SetupCheckButton { await setup.recheck(profile: profile, engine: engine) }
            SetupDocsLink(url: VoiceSetupRules.talkDocs)
        } header: {
            Text("Access")
        }
    }

    @ViewBuilder private var runsOnSection: some View {
        let choices: [(id: String, title: String, subtitle: String?)] = engine == .gptLive
            ? [
                ("auto", String(localized: "Auto"), String(localized: "ChatGPT sign-in first, then API key, then Nous credits")),
                ("subscription", String(localized: "ChatGPT sign-in"), nil),
                ("api_key", String(localized: "OpenAI API key"), String(localized: "Billed per minute")),
                ("nous", String(localized: "Nous credits"), String(localized: "Billed per second")),
            ]
            : [
                ("auto", String(localized: "Auto"), String(localized: "xAI sign-in first, then API key")),
                ("subscription", String(localized: "SuperGrok / X Premium+ sign-in"), nil),
                ("api_key", String(localized: "xAI API key"), nil),
            ]
        Section("Runs On") {
            ForEach(choices, id: \.id) { choice in
                LiveChoiceRow(
                    title: choice.title,
                    subtitle: choice.subtitle,
                    isSelected: info.auth == choice.id
                ) {
                    Task { await setup.setEngineAuth(engine, auth: choice.id, profile: profile) }
                }
            }
        }
    }

    @ViewBuilder private var voiceAndModelSection: some View {
        Section {
            NavigationLink {
                LiveVoicePickerView(setup: setup, profile: profile, engine: engine, usesChatGPT: info.usesChatGPTVoices, voiceModel: voiceModel)
                    .settingsPage(back: engine.title)
            } label: {
                LabeledContent("Voice", value: voiceDisplayName)
            }

            switch engine {
            case .gptLive:
                // Per design handoff: GPT-Live model shows "Default"; no model id is invented.
                LabeledContent("Model", value: String(localized: "Default"))
            case .grokLive:
                LabeledContent("Model", value: info.model)
            case .geminiLive:
                let availableModels = geminiModels?.models.filter(\.conversational) ?? []
                if let error = setup.geminiModelsError(for: profile) {
                    LabeledContent("Model", value: String(localized: "Unavailable"))
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(Theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                } else if availableModels.isEmpty {
                    LabeledContent("Model", value: config.geminiModel)
                } else {
                    Picker("Model", selection: Binding(
                        get: { config.geminiModel },
                        set: { value in Task { await setup.setEngineModel(.geminiLive, model: value, profile: profile) } }
                    )) {
                        ForEach(availableModels) { model in
                            Text(model.label).tag(model.id)
                        }
                        if !availableModels.contains(where: { $0.id == config.geminiModel }) {
                            Text(config.geminiModel).tag(config.geminiModel)
                        }
                    }
                }
            case .elevenLabsLive:
                Picker("Model", selection: Binding(
                    get: { config.elevenLabsModel },
                    set: { value in Task { await setup.setEngineModel(.elevenLabsLive, model: value, profile: profile) } }
                )) {
                    Text("Mini").tag("eleven_realtime_v1_mini")
                    Text("Max").tag("eleven_realtime_v1_max")
                }
            }
        } header: {
            Text("Voice & Model")
        } footer: {
            Text(engineFooter)
        }
    }

    @ViewBuilder private var geminiOptionsSection: some View {
        Section {
            Picker("Turn Detection", selection: Binding(
                get: { config.geminiTurnDetection },
                set: { value in Task { await setup.setGeminiTurnDetection(value, profile: profile) } }
            )) {
                Text("Patient").tag("patient")
                Text("Balanced").tag("balanced")
                Text("Snappy").tag("snappy")
            }
            Toggle("Google Search", isOn: Binding(
                get: { config.geminiGoogleSearch },
                set: { value in Task { await setup.setGeminiGoogleSearch(value, profile: profile) } }
            ))
        } header: {
            Text("Gemini Live")
        } footer: {
            Text("Balanced listens for natural pauses. Turn on Google Search to let Gemini Live check the web directly during a call.")
        }
    }

    private var activeVoices: [BotVoiceModel.Voice] {
        voiceModel?.liveVoices(for: engine, usesChatGPT: info.usesChatGPTVoices)
            ?? (engine == .gptLive
                ? (info.usesChatGPTVoices ? BotVoiceModel.chatGPTVoices : BotVoiceModel.realtimeVoices)
                : engine.voices.map { BotVoiceModel.Voice(id: $0, name: engine == .geminiLive ? $0 : $0.capitalized) })
    }

    private var voiceDisplayName: String {
        let resolvedID = Self.resolvedVoiceID(stored: info.voice, in: activeVoices, engine: engine, usesChatGPT: info.usesChatGPTVoices)
        if let found = activeVoices.first(where: { $0.id.caseInsensitiveCompare(resolvedID) == .orderedSame }) {
            return found.name
        }
        return engine == .geminiLive ? resolvedID : resolvedID.capitalized
    }

    /// Resolves a stored voice id against the active voice list: for example, when GPT-Live runs
    /// on ChatGPT sign-in and the stored voice is `cedar` (an API-key voice), display `sol`.
    static func resolvedVoiceID(stored: String, in voices: [BotVoiceModel.Voice], engine: VoiceLiveEngine, usesChatGPT: Bool) -> String {
        if voices.contains(where: { $0.id.caseInsensitiveCompare(stored) == .orderedSame }) {
            return stored
        }
        if engine == .gptLive, usesChatGPT, let fallback = voices.first?.id {
            return fallback
        }
        return stored
    }

    private var engineFooter: String {
        switch engine {
        case .gptLive:
            if info.usesChatGPTVoices {
                return String(localized: "With ChatGPT sign-in, GPT-Live speaks in ChatGPT’s own voices (Sol and others). On an API key or Nous credits, Cedar is the default.")
            }
            return String(localized: "Cedar is GPT-Live’s default voice. Live calls send your voice straight to OpenAI.")
        case .grokLive:
            return String(localized: "Live calls send your voice straight to xAI using your SuperGrok / X Premium+ sign-in or xAI API key.")
        case .geminiLive:
            return String(localized: "Kore is Gemini Live’s default voice. Live calls send your voice straight to Google using your Gemini API key.")
        case .elevenLabsLive:
            return String(localized: "Auto never picks ElevenLabs. Calls stop after 10 minutes and are billed per minute by ElevenLabs.")
        }
    }
}

/// Choice row (`liveChoiceRow` / `liveChoiceRowSelected`) for Runs On.
private struct LiveChoiceRow: View {
    let title: String
    let subtitle: String?
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(Theme.primaryText)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.ink)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Per-engine live voice picker (`voiceLiveVoices`, `liveVoiceRow`).
private struct LiveVoicePickerView: View {
    let setup: VoiceSetup
    let profile: String?
    let engine: VoiceLiveEngine
    let usesChatGPT: Bool
    let voiceModel: BotVoiceModel?

    private var selectedVoice: String {
        let stored = setup.liveConfig(for: profile).voice(for: engine)
        return LiveVoiceEngineView.resolvedVoiceID(stored: stored, in: voices, engine: engine, usesChatGPT: usesChatGPT)
    }

    private var voices: [BotVoiceModel.Voice] {
        if let voiceModel {
            return voiceModel.liveVoices(for: engine, usesChatGPT: usesChatGPT)
        }
        if engine == .gptLive {
            return usesChatGPT ? BotVoiceModel.chatGPTVoices : BotVoiceModel.realtimeVoices
        }
        return engine.voices.map { BotVoiceModel.Voice(id: $0, name: engine == .geminiLive ? $0 : $0.capitalized) }
    }

    var body: some View {
        Form {
            Section {
                ForEach(voices) { voice in
                    VoiceChoiceRow(
                        voice: voice,
                        kind: engine.title,
                        isSelected: selectedVoice.caseInsensitiveCompare(voice.id) == .orderedSame,
                        canPreview: engine == .gptLive && !usesChatGPT && (voiceModel?.canPreview(voice.id, realtime: true) == true),
                        isPreviewing: voiceModel?.previewing == voice.id,
                        onSelect: { Task { await setup.setEngineVoice(engine, voice: voice.id, profile: profile) } },
                        onPreview: { voiceModel?.preview(voice.id, realtime: true) }
                    )
                }
            } footer: {
                if engine == .gptLive && usesChatGPT {
                    Text("ChatGPT sign-in uses its own voice list (Sol, Arbor, Breeze and others).")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Voice")
        .onDisappear { voiceModel?.stopPreview() }
    }
}

/// Settings → Voice & Audio, from Settings.
struct VoiceSettingsRow: View {
    let workspace: BotWorkspace?

    var body: some View {
        NavigationLink {
            VoiceSettingsView(workspace: workspace)
        } label: {
            SettingsRowLabel(symbol: "waveform", title: "Voice & Audio")
        }
    }
}

/// A Bot's voice (`botVoicePicker`): its Realtime voice for Talk, and its provider, voice and
/// speed for replies and voice messages. Saved to the Bot's profile on the gateway.
struct BotVoiceView: View {
    let model: BotVoiceModel
    /// This Bot's (or the gateway's) Talk, Listen and voice messages, when known.
    var setup: VoiceSetup?
    /// True in Edit Bot → Voice (exposes server-backed live voice controls for `model.profile`);
    /// false when opened as a subpage from Voice & Audio, which already shows Live Voice.
    var showsLiveVoice: Bool = true
    @State private var typedVoice = ""
    /// The provider `typedVoice` was typed for, so it's never saved as another's.
    @State private var typedFor = ""
    @FocusState private var typingVoice: Bool
    @State private var keyEntry: VoiceKeyEntry?

    var body: some View {
        Form {
            if let setup {
                // A Bot's own: the gateway's own statuses show on Voice & Audio.
                VoiceSetupSections(setup: setup, profile: model.profile, keyEntry: $keyEntry)
            }
            if let failure = model.failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.danger)
                }
            }
            if let setup, showsLiveVoice {
                LiveVoiceSettingsSection(
                    setup: setup,
                    profile: model.profile,
                    voiceModel: model,
                    useHermesVoiceOnThisDevice: .constant(false),
                    showsDeviceOverride: false,
                    backTitle: String(localized: "\(model.title)’s Voice")
                )
            } else if setup == nil {
                Section {
                    ForEach(BotVoiceModel.realtimeVoices) { voice in
                        VoiceChoiceRow(
                            voice: voice, kind: String(localized: "realtime"),
                            isSelected: model.realtimeVoice == voice.id,
                            canPreview: model.canPreview(voice.id, realtime: true), isPreviewing: model.previewing == voice.id,
                            onSelect: { Task { await model.setRealtimeVoice(voice.id) } },
                            onPreview: { model.preview(voice.id, realtime: true) }
                        )
                    }
                } header: {
                    Text("Realtime (Talk)")
                } footer: {
                    Text(realtimePreviewNote)
                }
            }
            Section {
                Picker("Provider", selection: Binding(get: { model.providerID }, set: { id in pickProvider(id) })) {
                    ForEach(BotVoiceModel.providers) { provider in
                        Text(provider.title).tag(provider.id)
                    }
                }
                if model.provider.voiceKey != nil {
                    if model.voices.isEmpty {
                        // Providers without a list: the voice's name, as the provider spells it.
                        LabeledContent("Voice") {
                            HStack(spacing: 12) {
                                // The row's own label names it; inside the stack the Mac would show the field's too.
                                TextField("Voice", text: $typedVoice, prompt: Text(String(localized: "Default")))
                                    .labelsHidden()
                                    .multilineTextAlignment(.trailing)
                                    .focused($typingVoice)
                                    .onSubmit { saveTypedVoice() }
                                    .autocorrectionDisabled()
                                if model.canPreview(typedVoice, realtime: false) {
                                    VoicePreviewButton(name: model.voiceTitle, isPreviewing: model.previewing == typedVoice) {
                                        model.preview(typedVoice, realtime: false)
                                    }
                                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                                }
                            }
                        }
                        // The saved voice, as it is now, until the person types another.
                        .onAppear { showSavedVoice() }
                        .onChange(of: model.voice) { if !typingVoice { showSavedVoice() } }
                        .onChange(of: typingVoice) { _, typing in if !typing { saveTypedVoice() } }
                    } else {
                        NavigationLink {
                            ProviderVoicesView(model: model)
                                .settingsPage(back: String(localized: "\(model.title)’s Voice"))
                        } label: {
                            LabeledContent("Voice", value: model.voiceTitle)
                        }
                    }
                }
                Picker("Speed", selection: Binding(get: { model.speed }, set: { value in Task { await model.setSpeed(value) } })) {
                    ForEach([0.75, 1, 1.25, 1.5], id: \.self) { value in
                        Text(ListenSpeed.label(value)).tag(value)
                    }
                }
            } header: {
                Text("Replies and Voice Messages")
            } footer: {
                Text("Saved to \(model.title)’s profile on the gateway (tts.provider, tts.\(model.providerID).\(model.provider.voiceKey ?? "voice")).")
                if model.direct == nil {
                    Text("Previews come from the gateway, so only the saved voice plays.")
                }
            }
        }
        .formStyle(.grouped)
        .voiceSetup(setup, profile: model.profile, keyEntry: $keyEntry)
        // A key saved here or on Voice & Audio can change what previews and lists the gateway gives.
        .task(id: model.setup?.keysSaved) { await model.refreshAccessIfKeysSaved() }
        // Another provider's voice replaces the typed one.
        .onChange(of: model.providerID) { showSavedVoice() }
        .navigationTitle("\(model.title)’s Voice")
        .overlay {
            if model.isLoading { Spinner(size: .regular) }
        }
        .onDisappear {
            model.stopPreview()
            saveTypedVoice()
        }
    }

    /// Which Realtime voices preview, and with what (`docs/voice.md` §6).
    private var realtimePreviewNote: String {
        model.canPreview(VoiceProfile.defaultRealtimeVoice, realtime: true)
            ? String(localized: "Marin and Cedar preview with OpenAI’s speech model. The others play only in Talk.")
            : String(localized: "Realtime voices preview with OpenAI’s speech model when OpenAI is the voice for replies. They all play in Talk.")
    }

    private func showSavedVoice() {
        typedVoice = model.voice ?? ""
        typedFor = model.providerID
    }

    /// A typed voice is saved when the field is left, not only on Return, and only as the voice
    /// of the provider it was typed for.
    private func saveTypedVoice() {
        guard let typed = pendingTypedVoice() else { return }
        // A cleared field saves the provider's default, and shows it.
        if typed.trimmingCharacters(in: .whitespaces).isEmpty, let fallback = VoiceProfile.savedVoice(typed, provider: typedFor) {
            typedVoice = fallback
        }
        Task { await model.setVoice(typed, for: typedFor) }
    }

    private func pendingTypedVoice() -> String? {
        guard model.provider.voiceKey != nil, model.voices.isEmpty, typedFor == model.providerID,
              typedVoice.trimmingCharacters(in: .whitespaces) != (model.voice ?? "") else { return nil }
        return typedVoice
    }

    /// A voice still being typed is saved for its own provider first, then the new provider.
    private func pickProvider(_ id: String) {
        let typed = pendingTypedVoice()
        let provider = typedFor
        typedFor = ""
        typingVoice = false
        Task {
            if let typed { await model.setVoice(typed, for: provider) }
            await model.setProvider(id)
            // Also when the provider didn't change (a refused save), so the field saves again.
            showSavedVoice()
        }
    }
}

/// The provider's voices, with previews where the gateway allows them.
private struct ProviderVoicesView: View {
    let model: BotVoiceModel

    var body: some View {
        List {
            // A preview or a pick that failed says why here too, not only on the page below.
            if let failure = model.failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.danger)
                }
            }
            Section {
                ForEach(model.voices) { voice in
                    VoiceChoiceRow(
                        voice: voice, kind: model.provider.title,
                        isSelected: model.voice == voice.id,
                        canPreview: model.canPreview(voice.id, realtime: false), isPreviewing: model.previewing == voice.id,
                        onSelect: { Task { await model.setVoice(voice.id, for: model.providerID) } },
                        onPreview: { model.preview(voice.id, realtime: false) }
                    )
                }
            } footer: {
                if model.direct == nil {
                    Text("Previews come from the gateway, so only the saved voice plays.")
                }
            }
        }
        .navigationTitle("Voice")
        .onDisappear { model.stopPreview() }
    }
}

/// A voice to pick (`voiceRow`, `voiceRowSelected`): a radio, its name and character, and a
/// preview button.
private struct VoiceChoiceRow: View {
    let voice: BotVoiceModel.Voice
    let kind: String
    let isSelected: Bool
    let canPreview: Bool
    let isPreviewing: Bool
    let onSelect: () -> Void
    let onPreview: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(isSelected ? Theme.ink : Theme.tertiaryText)
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(voice.name)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text([voice.detail, kind].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // "Marin, Warm and unhurried, realtime" (`docs/voice.md` §6).
            .accessibilityLabel([voice.name, voice.detail, kind].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            if canPreview {
                VoicePreviewButton(name: voice.name, isPreviewing: isPreviewing, action: onPreview)
                    // The radio and this button stop growing at the first accessibility size, so
                    // the name keeps its room and never breaks inside a word.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
    }
}

/// A voice row's play or stop button. Its own view, so its size follows the capped text size.
private struct VoicePreviewButton: View {
    let name: String
    let isPreviewing: Bool
    let action: () -> Void

    /// Grows with the text, from 34 pt at the default size.
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    var body: some View {
        Button(action: action) {
            Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(isPreviewing ? Theme.inkForeground : Theme.primaryText)
                .frame(width: size, height: size)
                .background(isPreviewing ? Theme.ink : Theme.controlFill, in: Circle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(isPreviewing ? "Stop preview" : "Preview \(name)")
    }
}

/// Edit Bot → Voice.
struct BotVoiceRow: View {
    let roster: BotRoster
    let profile: String
    let title: String
    var workspace: BotWorkspace?
    @State private var model: BotVoiceModel?

    var body: some View {
        if let model {
            NavigationLink {
                BotVoiceView(model: model, setup: workspace.map(VoiceSetup.of))
            } label: {
                LabeledContent("Voice", value: model.isLoading ? "" : model.realtimeTitle)
            }
        } else {
            LabeledContent("Voice", value: "")
                .task {
                    guard roster.isConnected else { return }
                    let model = BotVoiceModel(backend: roster.backendClient, profile: profile, title: title, setup: workspace.map(VoiceSetup.of))
                    self.model = model
                    await model.load()
                }
        }
    }
}

#if os(macOS)
/// Settings → Voice & Audio on the Mac.
struct MacVoicePane: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        NavigationStack {
            VoiceSettingsView(workspace: app.currentWorkspace)
        }
    }
}
#endif

/// A voice feature's fallback note (`SetupNote`) whose Set Up… opens Settings → Voice & Audio:
/// the Settings sheet on iPhone and iPad, the Settings window's pane on the Mac.
struct VoiceSetupNote: View {
    let status: SetupStatus
    /// Before Settings opens: a call is minimised first, as a sheet over it would end it.
    var beforeOpening: () -> Void = {}

    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        SetupNote(status: status, actionTitle: String(localized: "Set Up…"), action: open)
    }

    private func open() {
        beforeOpening()
        #if os(macOS)
        UserDefaults.standard.set("voice", forKey: MacSettingsView.paneKey)
        openSettings()
        #else
        router?.showVoiceSettings()
        #endif
    }
}

/// Talk, Listen and voice messages on this gateway or Bot (`docs/voice.md` §6.1): each one's
/// state, what it falls back to, the fix the app can make (a key, a voice) and how to set it up
/// elsewhere, with Check Again.
struct VoiceSetupSections: View {
    let setup: VoiceSetup
    var profile: String?
    /// The key the person is adding: its sheet hangs off the page (`voiceSetup(_:profile:keyEntry:)`).
    @Binding var keyEntry: VoiceKeyEntry?
    /// Choose a Voice…: the page with the provider and voice pickers; `nil` when they're on this one.
    var onChooseVoice: (() -> Void)?

    var body: some View {
        ForEach(setup.statuses(for: profile)) { status in
            SetupSection(status, check: { await setup.recheck(profile: profile) }, fix: fix(for: status))
        }
    }

    /// The action for a status's fix: microphone settings, a key the gateway is missing, or the voice pickers.
    private func fix(for status: SetupStatus) -> (() -> Void)? {
        guard let setupFix = status.fix else { return nil }
        if setupFix == .openSettings {
            return { DeviceSetup.openSettings(.microphone) }
        }
        if setupFix == .linkBotMode {
            return nil
        }
        let facts = profile.flatMap { setup.botFacts[$0] } ?? setup.facts
        let feature = status.id.split(separator: "@").first.map(String.init) ?? status.id
        switch feature {
        case "voice.talk", "voice.call":
            let engine = facts?.live?.engine ?? .gptLive
            let key = facts?.liveKeyRejected?.key ?? engine.primaryEnvKey
            let dest = setup.destination(for: profile)
            return { keyEntry = VoiceKeyEntry(name: key, profile: profile, engine: engine, destination: dest) }
        case "voice.listen":
            if let key = facts?.missingSpeechKey {
                let dest = setup.destination(for: profile)
                return { keyEntry = VoiceKeyEntry(name: key, profile: profile, destination: dest) }
            }
            return onChooseVoice
        case "voice.messages":
            guard let key = facts?.missingTranscriptionKey else { return nil }
            let dest = setup.destination(for: profile)
            return { keyEntry = VoiceKeyEntry(name: key, profile: profile, destination: dest) }
        case "voice.transcription":
            if let key = facts?.missingLiveTranscriptionKey {
                let dest = setup.destination(for: profile)
                return { keyEntry = VoiceKeyEntry(name: key, profile: profile, destination: dest) }
            }
            return { Task { await setup.turnOnLiveTranscription(profile: profile) } }
        case "voice.wake":
            return { Task { await setup.turnOnWakeWord() } }
        default:
            return nil
        }
    }
}

/// A provider key the person is adding for a pinned destination, profile and optional live engine.
struct VoiceKeyEntry: Identifiable {
    let name: String
    var profile: String? = nil
    var engine: VoiceLiveEngine? = nil
    var destination: VoiceKeyDestination? = nil
    var id: String { "\(destination?.workspaceID.uuidString ?? ""):\(profile ?? ""):\(engine?.rawValue ?? ""):\(name)" }
}

extension View {
    /// The key sheet, optional device-code OAuth sheet and setup check for a page with `VoiceSetupSections`.
    func voiceSetup(_ setup: VoiceSetup?, profile: String?, keyEntry: Binding<VoiceKeyEntry?>, showsSignIn: Bool = false) -> some View {
        sheet(item: keyEntry) { entry in
            if let setup {
                VoiceKeySheet(
                    name: entry.name,
                    setup: setup,
                    profile: entry.profile ?? profile,
                    engine: entry.engine,
                    destination: entry.destination
                )
            }
        }
        .sheet(item: Binding(
            get: { showsSignIn ? setup?.activeDeviceSignIn : nil },
            set: { if $0 == nil { setup?.cancelSignIn() } }
        )) { signIn in
            if let setup {
                VoiceDeviceSignInSheet(signIn: signIn, setup: setup)
            }
        }
        .alert(setup?.fixError?.headline ?? "", isPresented: Binding(get: { setup?.fixError != nil }, set: { if !$0 { setup?.fixError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(setup?.fixError?.explanation ?? "")
        }
        .task(id: VoiceSetupCheckKey(profile: profile, connected: setup?.isBackendConnected ?? false)) {
            await setup?.check(profile: profile)
        }
    }
}

private struct VoiceSetupCheckKey: Equatable {
    let profile: String?
    let connected: Bool
}

/// Device-code OAuth sign-in sheet (`openai-codex`, `xai-oauth`): shows `userCode` with Copy
/// before opening a verification page that requires manual entry, counts down safely to expiry,
/// and renders an expired recovery state if the code expires while in the browser.
struct VoiceDeviceSignInSheet: View {
    let signIn: VoiceSetup.ActiveDeviceSignIn
    let setup: VoiceSetup

    @Environment(\.scenePhase) private var scenePhase
    @State private var copied = false

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let now = context.date
                let expired = signIn.isExpired || now >= signIn.expiresAt
                Form {
                    if expired {
                        Section {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("This sign-in code expired")
                                        .font(.headline)
                                        .foregroundStyle(Theme.primaryText)
                                    Text("Start over to get a fresh verification code and link.")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.secondaryText)
                                }
                            } icon: {
                                Image(systemName: "clock.badge.exclamationmark")
                                    .foregroundStyle(Theme.warning)
                            }
                            Button("Start Over") {
                                copied = false
                                Task { await setup.restartSignIn(signIn) }
                            }
                        }
                    } else {
                        if !signIn.userCode.isEmpty {
                            Section {
                                HStack(spacing: 12) {
                                    Text(signIn.userCode)
                                        .font(.title2.monospaced().weight(.semibold))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Button {
                                        Pasteboard.copy(signIn.userCode)
                                        copied = true
                                    } label: {
                                        Label(copied ? String(localized: "Copied") : String(localized: "Copy"),
                                              systemImage: copied ? "checkmark" : "doc.on.doc")
                                    }
                                }
                                .padding(.vertical, 4)
                            } header: {
                                Text("Verification Code")
                            } footer: {
                                if signIn.needsManualCode {
                                    Text("Copy this code, open the sign-in page, and enter it there to finish signing in.")
                                } else {
                                    Text("Keep this code handy if the sign-in page asks you to confirm it.")
                                }
                            }
                        }

                        Section {
                            Button {
                                if !signIn.userCode.isEmpty {
                                    Pasteboard.copy(signIn.userCode)
                                    copied = true
                                }
                                setup.openActiveSignInBrowser()
                            } label: {
                                Label(
                                    signIn.needsManualCode
                                        ? String(localized: "Copy Code & Open Sign-In Page")
                                        : String(localized: "Open Sign-In Page"),
                                    systemImage: "safari"
                                )
                            }
                            HStack(spacing: 8) {
                                Spinner()
                                Text("Waiting for sign-in…")
                                    .foregroundStyle(Theme.secondaryText)
                                Spacer()
                                if now < signIn.expiresAt {
                                    Text(timerInterval: now...signIn.expiresAt, countsDown: true)
                                        .font(.footnote.monospacedDigit())
                                        .foregroundStyle(Theme.tertiaryText)
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
            .navigationTitle(signIn.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(signIn.isExpired ? String(localized: "Close") : String(localized: "Cancel")) {
                        setup.cancelSignIn()
                    }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { setup.checkActiveSignInExpiry() }
            }
        }
        .frame(minWidth: 380, minHeight: 260)
    }
}

/// A provider key for the gateway (`PUT /api/env`, or `config.set` for `voice.*.api_key` config
/// paths): typed here, sent once, kept nowhere, never logged.
struct VoiceKeySheet: View {
    let name: String
    let setup: VoiceSetup
    var profile: String?
    var engine: VoiceLiveEngine?
    var destination: VoiceKeyDestination? = nil

    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @State private var isSaving = false
    @State private var failure: Problem?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField(name, text: $value)
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                } footer: {
                    if name.contains(".") {
                        Text("Saved in the gateway’s config for \(profile ?? String(localized: "Hermes")) (\(name)). This app doesn’t keep it.")
                    } else {
                        Text("Saved in the gateway’s settings for \(profile ?? String(localized: "Hermes")) (\(name) in its .env). This app doesn’t keep it.")
                    }
                }
                if let failure {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(failure.headline)
                                    .foregroundStyle(Theme.danger)
                                if let explanation = failure.explanation {
                                    Text(explanation)
                                        .font(.footnote)
                                        .foregroundStyle(Theme.secondaryText)
                                }
                            }
                        } icon: {
                            Image(systemName: failure.symbol)
                                .foregroundStyle(Theme.danger)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Add Key")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(value.trimmingCharacters(in: .whitespaces).isEmpty || isSaving)
                }
            }
        }
        .frame(minWidth: 380, minHeight: 220)
    }

    private func save() {
        isSaving = true
        let typed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            defer { isSaving = false }
            do {
                try await setup.saveKey(
                    name,
                    value: typed,
                    profile: profile,
                    engine: engine,
                    pinnedDestination: destination
                )
                value = ""
                dismiss()
            } catch {
                // Hermes's own reason when it gave one (a pinned key, a name it won't take).
                failure = setup.changeProblem(error)
            }
        }
    }
}

/// Why "Hey Hermes" isn't listening, under its switch (`docs/voice.md` §4.6, `docs/errors.md`
/// §9.4): the cause with Try Again, or who has the microphone while it waits.
private struct WakeStatusLine: View {
    let retry: () -> Void

    var body: some View {
        if let problem = HeyHermes.shared.problem {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(problem.headline)
                            .font(.footnote.weight(.semibold))
                        if let cause = problem.cause {
                            Text(cause)
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                } icon: {
                    Image(systemName: problem.symbol)
                        .foregroundStyle(Theme.danger)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 8)
                Button("Try Again", action: retry)
                    .font(.footnote.weight(.semibold))
            }
        } else if let paused = HeyHermes.shared.pausedLine {
            Label(paused, systemImage: "pause.circle")
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
        }
    }
}
