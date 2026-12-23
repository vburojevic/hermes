import HermesKit
import HermesMarkdown
import SwiftUI

/// Settings → Voice & Audio (`voiceAudio`, Mac `macVoiceAudio`; `docs/voice.md` §6): the voice a
/// call speaks in, setup folded to one line, then calls, reading aloud and transcription. Each card
/// says whether its choices are kept on the gateway or on this device.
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
    @State private var isFrontmost = true

    /// Whose voice the gateway's own profile keeps.
    private static let owner = "Hermes"

    private struct OpenedLiveEngine: Identifiable, Hashable {
        let profile: String?
        let engine: VoiceLiveEngine
        var id: String { "\(profile ?? ""):\(engine.rawValue)" }
    }

    var body: some View {
        let setup = workspace.map(VoiceSetup.of)
        Form {
            if let setup {
                CallVoiceCard(
                    setup: setup, profile: nil, voiceModel: hermesVoice, owner: Self.owner,
                    usesHermesVoiceHere: useHermesVoiceOnThisDevice, keyEntry: $keyEntry,
                    onOpenEngine: { openedTargetEngine = OpenedLiveEngine(profile: nil, engine: $0) })
                VoiceHealthStrip(
                    setup: setup, keyEntry: $keyEntry,
                    onChooseVoice: hermesVoice.map { _ in { showsHermesVoice = true } })
            }
            voiceCalls(setup)
            readAloud
            transcription
        }
        .formStyle(.grouped)
        // An engine's page and its voices show the sign-in sheet themselves while they're open.
        .voiceSetup(setup, profile: nil, keyEntry: $keyEntry, showsSignIn: isFrontmost)
        .onAppear { isFrontmost = true }
        .onDisappear { isFrontmost = false }
        .stopsVoicePreviews(hermesVoice)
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

    // MARK: Voice Calls

    @ViewBuilder
    private func voiceCalls(_ setup: VoiceSetup?) -> some View {
        if let setup {
            VoiceCallRows(
                setup: setup, profile: nil, owner: Self.owner, voiceModel: hermesVoice,
                usesHermesVoiceHere: useHermesVoiceOnThisDevice, backTitle: String(localized: "Voice & Audio"),
                keyEntry: $keyEntry)
        }
        Section {
            Toggle("Use Hermes Voice on this device", isOn: $useHermesVoiceOnThisDevice)
                .accessibilityIdentifier("voice.live.deviceOverride")
            // A live engine hears the pause itself.
            if showsPause(setup) {
                Picker("Answer after a pause of", selection: $pause) {
                    Text("Short").tag(Endpointer.Pause.short.rawValue)
                    Text("Normal").tag(Endpointer.Pause.normal.rawValue)
                    Text("Long").tag(Endpointer.Pause.long.rawValue)
                }
                .accessibilityIdentifier("voice.pause")
            }
            // docs/voice.md §4.2 and §4.7.
            Toggle("Working sound", isOn: $workingSound)
                .disabled(!sounds)
            Toggle("End call by voice", isOn: $endByVoice)
        } header: {
            VoiceCardHeader(title: setup == nil ? String(localized: "Voice Calls") : nil, scope: .device)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if setup == nil {
                    Text("Connect a gateway with Bot Mode to configure live voice engines. Talk uses Hermes Voice on this \(VoiceSetup.device).")
                }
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
        } header: {
            VoiceCardHeader(scope: .device)
        } footer: {
            #if os(iOS)
            Text("Say “Hey Hermes” to start a call while this \(VoiceSetup.device) is charging and Hermes is open. The microphone streams to the gateway while it listens, and the gateway’s wake word engine hears the words; Hermes may install that engine the first time.")
            #else
            Text("Say “Hey Hermes” to start a call while Hermes is open. The microphone streams to the gateway while it listens, and the gateway’s wake word engine hears the words; Hermes may install that engine the first time.")
            #endif
        }
    }

    private func showsPause(_ setup: VoiceSetup?) -> Bool {
        guard let setup else { return true }
        return VoiceCallPlan(
            state: setup.liveEnginesState(for: nil), live: setup.liveStatus(for: nil),
            savedMode: setup.liveConfig(for: nil).voiceChatMode, usesHermesVoiceHere: useHermesVoiceOnThisDevice,
            cantStart: setup.enginesThatCantStart(for: nil)
        ).showsPause
    }

    // MARK: Read Aloud & Voice Messages

    @ViewBuilder
    private var readAloud: some View {
        if let hermesVoice {
            Section {
                RepliesVoiceRow(model: hermesVoice) { showsHermesVoice = true }
            } header: {
                VoiceCardHeader(title: String(localized: "Read Aloud & Voice Messages"), scope: .gateway(Self.owner))
            }
        }
        Section {
            Picker("Speed", selection: $speed.rate) {
                ForEach(ListenSpeed.steps, id: \.self) { value in
                    Text(ListenSpeed.label(value)).tag(value)
                }
            }
            Picker("Code and tables", selection: $codeAndTables) {
                Text("Describe them").tag(SpokenDetail.describe.rawValue)
                Text("Skip").tag(SpokenDetail.skip.rawValue)
            }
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
        } header: {
            VoiceCardHeader(title: hermesVoice == nil ? String(localized: "Read Aloud & Voice Messages") : nil, scope: .device)
        }
    }

    // MARK: Transcription & Audio

    private var transcription: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Text("Transcribe calls on")
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityHidden(true)
                Picker("Transcribe calls on", selection: $transcribeOn) {
                    Text("This \(VoiceSetup.device)").tag(TalkPreferences.TranscribeOn.device)
                    Text("The Gateway").tag(TalkPreferences.TranscribeOn.gateway)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("voice.transcribeOn")
                Group {
                    if transcribeOn == .gateway {
                        Text("In a call, your voice goes to the gateway as you speak and its provider transcribes it, which may be paid. Voice messages and dictation transcribe on this device.")
                    } else {
                        Text("Private and free: nothing you say leaves this \(VoiceSetup.device) until you send it. Speech models download once per language and work offline.")
                    }
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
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
            Toggle("Sounds and haptics", isOn: $sounds)
        } header: {
            VoiceCardHeader(title: String(localized: "Transcription & Audio"), scope: .device)
        } footer: {
            Text("A tone when Talk starts listening, sends and ends.")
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

// MARK: - The page's parts

/// Where a card's choices are kept (`voiceScopeTag`, Mac `macVoiceScopeLabel`; `docs/voice.md` §6).
enum VoiceScope {
    /// The profile's, shared by every device: "On the gateway · Hermes".
    case gateway(String)
    /// This device's alone.
    case device

    var title: String {
        switch self {
        case .gateway(let owner): String(localized: "On the gateway · \(owner)")
        case .device: String(localized: "On this \(VoiceSetup.device) only")
        }
    }

    var symbol: String {
        switch self {
        case .gateway: return "server.rack"
        case .device:
            #if os(macOS)
            return "laptopcomputer"
            #else
            return UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
            #endif
        }
    }
}

/// A card's title and scope tag (`voicePillarHeader`). A pillar's later cards carry only the tag.
private struct VoiceCardHeader: View {
    var title: String?
    let scope: VoiceScope

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let title {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(Theme.primaryText)
                    .accessibilityAddTraits(.isHeader)
            }
            // Wraps at the largest text sizes, so it isn't a one-line tag.
            Label(scope.title, systemImage: scope.symbol)
                .font(.caption.weight(.medium))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
        .padding(.bottom, 2)
    }
}

/// The voice a call speaks in here: the live engine's own, or the replies voice for Hermes Voice.
@MainActor
private struct CallVoice {
    let plan: VoiceCallPlan
    let name: String
    /// The engine and what it runs on, "GPT-Live · OpenAI API key".
    let line: String?
    /// Why Hermes Voice answers instead of the live voice the person may expect.
    let reason: String?
    /// The answering engine's voices, in its own order.
    let voices: [BotVoiceModel.Voice]
    let voiceID: String
    let engine: VoiceLiveEngine?

    init(setup: VoiceSetup, profile: String?, model: BotVoiceModel?, usesHermesVoiceHere: Bool) {
        let live = setup.liveStatus(for: profile)
        let config = setup.liveConfig(for: profile)
        plan = VoiceCallPlan(
            state: setup.liveEnginesState(for: profile), live: live,
            savedMode: config.voiceChatMode, usesHermesVoiceHere: usesHermesVoiceHere,
            cantStart: setup.enginesThatCantStart(for: profile)
        )
        switch plan.answers {
        case .live(let engine):
            let info = setup.liveInfo(for: engine, profile: profile)
            let voices = LiveVoicePickerView.voices(for: engine, usesChatGPT: info.usesChatGPTVoices, model: model)
            let id = LiveVoiceEngineView.resolvedVoiceID(
                stored: config.voice(for: engine), in: voices, engine: engine, usesChatGPT: info.usesChatGPTVoices)
            self.engine = engine
            self.voices = voices
            voiceID = id
            name = voices.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }?.name ?? id.capitalized
            line = [engine.title, info.runsOn].compactMap(\.self).joined(separator: " · ")
            reason = nil
        case .hermesVoice(let why):
            engine = nil
            voices = []
            voiceID = model?.voice ?? ""
            name = model.map(\.voiceTitle) ?? String(localized: "Hermes Voice")
            line = model.map { String(localized: "Hermes Voice · \($0.provider.title)") }
            reason = switch why {
            case .chosen: nil
            case .thisDevice: String(localized: "Hermes Voice is on for this \(VoiceSetup.device) only.")
            case .noneReady: String(localized: "No live voice is ready, so calls use Hermes Voice.")
            case .engineNotReady(let engine): String(localized: "\(engine.title) isn’t ready, so calls use Hermes Voice.")
            case .noLiveVoice: String(localized: "This gateway has no live voice, so calls use Hermes Voice.")
            }
        case .checking, .unknown:
            engine = nil
            voices = []
            voiceID = ""
            name = plan.answers == .checking ? String(localized: "Checking…") : String(localized: "Can’t check")
            line = nil
            reason = plan.answers == .checking ? nil : String(localized: "The gateway didn’t say which voice answers calls. Engines has the reason.")
        }
    }
}

/// The voice a call speaks in, at the top of the page (`callVoiceCard`, Mac `macCallVoiceCard`;
/// `docs/voice.md` §6): what answers and why, Play Preview, and the modes one tap away.
private struct CallVoiceCard: View {
    let setup: VoiceSetup
    let profile: String?
    let voiceModel: BotVoiceModel?
    /// Whose profile it's saved in: "Hermes", or the Bot's name.
    let owner: String
    let usesHermesVoiceHere: Bool
    @Binding var keyEntry: VoiceKeyEntry?
    /// An engine that isn't set up opens its page instead of being chosen.
    let onOpenEngine: (VoiceLiveEngine) -> Void

    @AppStorage(TalkPreferences.Key.transcribeOn) private var transcribeOn = TalkPreferences.TranscribeOn.device
    @Environment(\.dynamicTypeSize) private var typeSize

    private var call: CallVoice {
        CallVoice(setup: setup, profile: profile, model: voiceModel, usesHermesVoiceHere: usesHermesVoiceHere)
    }

    var body: some View {
        let call = call
        Section {
            summary(call)
            if let voiceModel, canPreview(call), let kind = voiceModel.previewNote(call.voiceID, engine: call.engine) {
                VoicePreviewNote(kind: kind, voiceName: call.name, provider: call.engine?.title ?? voiceModel.provider.title) {
                    voiceModel.previewAfterSaving(call.voiceID, engine: call.engine) {
                        await save(call.voiceID, for: call.engine)
                    }
                } access: {
                    if let engine = call.engine {
                        LiveVoiceAccessButtons(
                            setup: setup, profile: profile, info: setup.liveInfo(for: engine, profile: profile), keyEntry: $keyEntry)
                    }
                }
            }
            if !call.plan.choices.isEmpty {
                #if os(macOS)
                menus(call)
                #else
                VoiceEngineChips(choices: call.plan.choices, onPick: pick)
                #endif
            }
            if setup.liveStatus(for: profile)?.listsEngines == false {
                LiveVoicePrerequisite(
                    title: String(localized: "Update Hermes for more voices"),
                    detail: String(localized: "Hermes 1.0.3 or newer adds Grok Voice, Gemini Live, ElevenLabs and provider sign-in."),
                    symbol: "arrow.up.circle"
                )
            }
        } header: {
            VoiceCardHeader(title: String(localized: "Call Voice"), scope: .gateway(owner))
        } footer: {
            Text(privacyFooter)
        }
    }

    // MARK: What answers

    @ViewBuilder
    private func summary(_ call: CallVoice) -> some View {
        // At the accessibility sizes the words take the full width, with the button under them.
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(call.name)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                if let line = call.line {
                    Text(line)
                        .font(.subheadline)
                        .foregroundStyle(Theme.secondaryText)
                }
                if let reason = call.reason {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(Theme.primaryText)
                }
                if let talk = setup.status("talk", profile: profile) {
                    SetupStateLabel(state: talk.state)
                        .padding(.top, 2)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("voice.call.summary")
            if let voiceModel, canPreview(call) {
                VoicePreviewButton(name: call.name, state: voiceModel.previewState(call.voiceID, engine: call.engine), isProminent: true) {
                    voiceModel.preview(call.voiceID, engine: call.engine)
                }
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                .accessibilityIdentifier("voice.call.preview")
            }
        }
        .padding(.vertical, 4)
    }

    private func canPreview(_ call: CallVoice) -> Bool {
        switch call.plan.answers {
        case .live, .hermesVoice: true
        case .checking, .unknown: false
        }
    }

    // MARK: Switching

    private func pick(_ choice: VoiceCallPlan.Choice) {
        if let engine = choice.engine, choice.needsSetup {
            onOpenEngine(engine)
        } else if !choice.isSelected {
            voiceModel?.stopPreview()
            Task { await setup.setVoiceChatMode(choice.mode, profile: profile) }
        }
    }

    /// Saves through the previews' model, so a sample never speaks in the last voice.
    private func save(_ voice: String, for engine: VoiceLiveEngine?) async -> Bool {
        guard let voiceModel else { return false }
        guard let engine else { return await voiceModel.setVoice(voice, for: voiceModel.providerID) }
        return await voiceModel.setLiveVoice(voice, for: engine, in: setup)
    }

    #if os(macOS)
    @ViewBuilder
    private func menus(_ call: CallVoice) -> some View {
        Picker("Mode", selection: Binding(
            get: { call.plan.mode },
            set: { mode in
                if let choice = call.plan.choices.first(where: { $0.mode == mode }) { pick(choice) }
            }
        )) {
            ForEach(call.plan.choices) { choice in
                Text(choice.needsSetup ? String(localized: "\(choice.title) (needs setup)") : choice.title).tag(choice.mode)
            }
        }
        .accessibilityIdentifier("voice.live.mode")
        if let engine = call.engine, !call.voices.isEmpty {
            Picker("Voice", selection: Binding(
                get: { call.voices.first { $0.id.caseInsensitiveCompare(call.voiceID) == .orderedSame }?.id ?? call.voiceID },
                set: { voice in Task { _ = await save(voice, for: engine) } }
            )) {
                ForEach(call.voices) { Text($0.name).tag($0.id) }
            }
            .disabled(voiceModel == nil)
            .accessibilityIdentifier("voice.live.voice")
        }
    }
    #endif

    // MARK: Where the voice goes

    private var privacyFooter: String {
        let saved = String(localized: "Saved on the gateway for \(owner).")
        let clause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: transcribeOn == .gateway,
            gatewayTranscribes: setup.gatewayTranscribes(profile: profile),
            device: VoiceSetup.device
        )
        switch call.plan.answers {
        case .hermesVoice(.thisDevice):
            return String(localized: "This \(VoiceSetup.device) uses Hermes Voice instead of the gateway’s live voice setting: it \(clause) and answers in the replies voice.")
        case .hermesVoice(.chosen):
            return String(localized: "Hermes Voice \(clause) and answers in the replies voice. \(saved)")
        case .hermesVoice(.engineNotReady(let engine)):
            return String(localized: "\(engine.title) isn’t ready, so Talk uses Hermes Voice: it \(clause) and answers in the replies voice. \(saved)")
        case .hermesVoice(.noneReady):
            return String(localized: "No live engine is ready, so Talk uses Hermes Voice: it \(clause) and answers in the replies voice. \(saved)")
        case .hermesVoice(.noLiveVoice):
            return String(localized: "Talk uses Hermes Voice when no live engine is ready: it \(clause) and answers in the replies voice.")
        case .checking, .unknown:
            return saved
        case .live(let engine):
            let info = setup.liveInfo(for: engine, profile: profile)
            if info.runsOnNous {
                return String(localized: "Live calls send your voice to \(engine.vendor) on your Nous credits (billed per second). \(saved)")
            }
            if let runsOn = info.runsOn {
                return String(localized: "Live calls send your voice to \(engine.vendor) with your \(runsOn). \(saved)")
            }
            return String(localized: "Live calls send your voice to \(engine.vendor). \(saved)")
        }
    }
}

#if os(iOS)
/// The modes in one sideways row (`engineChip`), with the chosen one kept in view.
private struct VoiceEngineChips: View {
    let choices: [VoiceCallPlan.Choice]
    let onPick: (VoiceCallPlan.Choice) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: String? { choices.first(where: \.isSelected)?.id }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(choices) { choice in
                        VoiceEngineChip(choice: choice) { onPick(choice) }
                            .id(choice.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .scrollIndicators(.hidden)
            .onAppear { if let selected { proxy.scrollTo(selected, anchor: .center) } }
            .onChange(of: selected) {
                guard let selected else { return }
                withAnimation(reduceMotion ? nil : Theme.snappy) { proxy.scrollTo(selected, anchor: .center) }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Mode")
        .accessibilityIdentifier("voice.live.mode")
    }
}

/// One mode. An engine that isn't set up has a dashed ring and opens its page.
private struct VoiceEngineChip: View {
    let choice: VoiceCallPlan.Choice
    let action: () -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Button(action: action) {
            Text(choice.title)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .foregroundStyle(choice.isSelected ? Theme.inkForeground : choice.needsSetup ? Theme.secondaryText : Theme.primaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(choice.isSelected ? Theme.ink : Color.clear, in: Capsule())
                .overlay {
                    if choice.needsSetup {
                        // Inset on the chosen chip, where the ring would vanish into the fill's edge.
                        Capsule()
                            .inset(by: choice.isSelected ? 3 : 0.5)
                            .strokeBorder(
                                choice.isSelected ? Theme.inkForeground : Theme.tertiaryText,
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    } else if !choice.isSelected {
                        Capsule().strokeBorder(contrast == .increased ? Theme.secondaryText : Theme.separator, lineWidth: 1)
                    }
                }
                // The chip is 34 pt high and takes taps over 44.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityValue(choice.needsSetup ? Text("Needs setup") : Text(verbatim: ""))
        .accessibilityHint(choice.needsSetup ? Text("Opens its setup") : Text(verbatim: ""))
        .accessibilityAddTraits(choice.isSelected ? .isSelected : [])
        .accessibilityIdentifier("voice.live.mode.\(choice.mode)")
    }
}
#endif

/// What live voice needs before its engines can be listed, or a newer Hermes for more of them.
private struct LiveVoicePrerequisite: View {
    let title: String
    let detail: String
    let symbol: String
    var tint = Theme.secondaryText

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Every live engine with its state and page (`voiceLiveEngines`, `docs/voice.md` §6.2). Reading
/// or setting one up here never changes which one answers.
private struct LiveEnginesView: View {
    let setup: VoiceSetup
    let profile: String?
    let owner: String
    let voiceModel: BotVoiceModel?

    var body: some View {
        Form {
            Section {
                switch setup.liveEnginesState(for: profile) {
                case .ready:
                    ForEach(setup.liveEngineInfos(for: profile)) { info in
                        NavigationLink {
                            LiveVoiceEngineView(setup: setup, profile: profile, engine: info.engine, voiceModel: voiceModel)
                                .settingsPage(back: String(localized: "Engines"))
                        } label: {
                            LiveEngineRowLabel(info: info)
                        }
                        .accessibilityIdentifier("voice.live.engine.\(info.engine.rawValue)")
                    }
                case .botModeDisconnected:
                    LiveVoicePrerequisite(
                        title: String(localized: "Connect Bot Mode to manage live engines"),
                        detail: String(localized: "Live voice calls run through Bot Mode. Talk uses Hermes Voice without it."),
                        symbol: "person.2"
                    )
                    .accessibilityIdentifier("voice.live.prereq.botMode")
                case .routeMissing:
                    LiveVoicePrerequisite(
                        title: String(localized: "Update Hermes for live voice engines"),
                        detail: String(localized: "This gateway didn’t answer live voice status. Update Hermes Agent and restart it."),
                        symbol: "arrow.up.circle"
                    )
                    .accessibilityIdentifier("voice.live.prereq.update")
                    SetupCheckButton(check: { await setup.recheck(profile: profile) })
                case .failed(let message):
                    LiveVoicePrerequisite(
                        title: String(localized: "Couldn’t check live voice engines"),
                        detail: message, symbol: "exclamationmark.triangle", tint: Theme.warning
                    )
                    .accessibilityIdentifier("voice.live.prereq.failed")
                    SetupCheckButton(check: { await setup.recheck(profile: profile) })
                case .loading:
                    HStack(spacing: 10) {
                        Spinner()
                        Text("Checking live voice engines…")
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .accessibilityIdentifier("voice.live.prereq.loading")
                }
            } header: {
                VoiceCardHeader(scope: .gateway(owner))
            } footer: {
                Text("Each engine keeps its own voice. Setting one up here doesn’t change which one answers calls.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Engines")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

/// Voice Calls' gateway rows: the engines, and the answering engine's first voices with their
/// previews, then All Voices (`voicePickRow`, `docs/voice.md` §6).
private struct VoiceCallRows: View {
    let setup: VoiceSetup
    let profile: String?
    let owner: String
    let voiceModel: BotVoiceModel?
    let usesHermesVoiceHere: Bool
    let backTitle: String
    @Binding var keyEntry: VoiceKeyEntry?

    var body: some View {
        let call = CallVoice(setup: setup, profile: profile, model: voiceModel, usesHermesVoiceHere: usesHermesVoiceHere)
        Section {
            NavigationLink {
                LiveEnginesView(setup: setup, profile: profile, owner: owner, voiceModel: voiceModel)
                    .settingsPage(back: backTitle)
            } label: {
                LabeledContent("Engines", value: call.plan.enginesSummary ?? "")
            }
            .accessibilityIdentifier("voice.live.engines")
            if let engine = call.engine {
                #if os(iOS)
                // The Mac picks the voice from the card's own menu.
                let shown = VoiceShortlist.ids(call.voices.map(\.id), selected: call.voiceID)
                ForEach(call.voices.filter { shown.contains($0.id) }) { voice in
                    LiveVoiceChoice(
                        setup: setup, profile: profile, engine: engine, voice: voice,
                        isSelected: voice.id.caseInsensitiveCompare(call.voiceID) == .orderedSame,
                        voiceModel: voiceModel, keyEntry: $keyEntry)
                }
                #endif
                NavigationLink {
                    LiveVoicePickerView(setup: setup, profile: profile, engine: engine, voiceModel: voiceModel)
                        .settingsPage(back: backTitle)
                } label: {
                    LabeledContent("All Voices", value: engine.title)
                }
                .accessibilityIdentifier("voice.live.allVoices")
            }
        } header: {
            VoiceCardHeader(title: String(localized: "Voice Calls"), scope: .gateway(owner))
        }
    }
}

/// One of a live engine's voices, with its preview, on the page and in the engine's full list.
private struct LiveVoiceChoice: View {
    let setup: VoiceSetup
    let profile: String?
    let engine: VoiceLiveEngine
    let voice: BotVoiceModel.Voice
    let isSelected: Bool
    let voiceModel: BotVoiceModel?
    @Binding var keyEntry: VoiceKeyEntry?

    var body: some View {
        VoiceChoiceRow(
            voice: voice,
            kind: engine.title,
            isSelected: isSelected,
            preview: voiceModel?.previewState(voice.id, engine: engine),
            onSelect: { Task { await choose() } },
            onPreview: { voiceModel?.preview(voice.id, engine: engine) }
        ) {
            if let kind = voiceModel?.previewNote(voice.id, engine: engine) {
                VoicePreviewNote(kind: kind, voiceName: voice.name, provider: engine.title) {
                    voiceModel?.previewAfterSaving(voice.id, engine: engine) { await choose() }
                } access: {
                    LiveVoiceAccessButtons(
                        setup: setup, profile: profile, info: setup.liveInfo(for: engine, profile: profile), keyEntry: $keyEntry)
                }
            }
        }
    }

    /// Saves the voice through the previews' model, so a sample never speaks in the last one.
    @discardableResult
    private func choose() async -> Bool {
        if let voiceModel { return await voiceModel.setLiveVoice(voice.id, for: engine, in: setup) }
        return await setup.setEngineVoice(engine, voice: voice.id, profile: profile)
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
    /// The voice list shows the sign-in sheet itself while it's open.
    @State private var showsVoices = false

    private var info: LiveEngineInfo { setup.liveInfo(for: engine, profile: profile) }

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
        .voiceSetup(setup, profile: profile, keyEntry: $keyEntry, showsSignIn: !showsVoices)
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

            LiveVoiceAccessButtons(setup: setup, profile: profile, info: info, keyEntry: $keyEntry)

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
                LiveVoicePickerView(setup: setup, profile: profile, engine: engine, voiceModel: voiceModel)
                    .onAppear { showsVoices = true }
                    .onDisappear { showsVoices = false }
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
    let voiceModel: BotVoiceModel?

    @State private var keyEntry: VoiceKeyEntry?

    private var info: LiveEngineInfo { setup.liveInfo(for: engine, profile: profile) }
    private var usesChatGPT: Bool { info.usesChatGPTVoices }
    private var needsSetup: Bool { info.state == .notSetUp || info.rejectedKey != nil }

    private var selectedVoice: String {
        let stored = setup.liveConfig(for: profile).voice(for: engine)
        return LiveVoiceEngineView.resolvedVoiceID(stored: stored, in: voices, engine: engine, usesChatGPT: usesChatGPT)
    }

    private var voices: [BotVoiceModel.Voice] {
        Self.voices(for: engine, usesChatGPT: usesChatGPT, model: voiceModel)
    }

    /// The engine's voices, bundled while the page's model is still loading.
    static func voices(for engine: VoiceLiveEngine, usesChatGPT: Bool, model: BotVoiceModel?) -> [BotVoiceModel.Voice] {
        if let model { return model.liveVoices(for: engine, usesChatGPT: usesChatGPT) }
        if engine == .gptLive {
            return usesChatGPT ? BotVoiceModel.chatGPTVoices : BotVoiceModel.realtimeVoices
        }
        return engine.voices.map { BotVoiceModel.Voice(id: $0, name: engine == .geminiLive ? $0 : $0.capitalized) }
    }

    var body: some View {
        Form {
            if needsSetup {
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
                    LiveVoiceAccessButtons(setup: setup, profile: profile, info: info, keyEntry: $keyEntry)
                }
            }
            Section {
                ForEach(voices) { voice in
                    LiveVoiceChoice(
                        setup: setup, profile: profile, engine: engine, voice: voice,
                        isSelected: selectedVoice.caseInsensitiveCompare(voice.id) == .orderedSame,
                        voiceModel: voiceModel, keyEntry: $keyEntry)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if engine == .gptLive {
                        if usesChatGPT {
                            Text("ChatGPT sign-in uses its own voice list (Sol, Arbor, Breeze and others).")
                        }
                        Text("GPT-Live plays a sample only in the voice you chose.")
                    }
                    if engine != .elevenLabsLive {
                        Text("A sample is one sentence said in a short live call, on the same plan or key as Talk.")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Voice")
        .voiceSetup(setup, profile: profile, keyEntry: $keyEntry, showsSignIn: true)
        // Set up now: the row that asked for it can play.
        .onChange(of: needsSetup) { if !needsSetup { voiceModel?.stopPreview() } }
        .stopsVoicePreviews(voiceModel)
    }
}

/// Sign In and Add Key for one live engine, on its page and beside a preview that needs them.
private struct LiveVoiceAccessButtons: View {
    let setup: VoiceSetup
    let profile: String?
    let info: LiveEngineInfo
    @Binding var keyEntry: VoiceKeyEntry?

    @Environment(\.dynamicTypeSize) private var typeSize

    private var engine: VoiceLiveEngine { info.engine }

    var body: some View {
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
    }
}

private extension VoiceSetup {
    /// The engine's row, or a not set up one while the gateway hasn't listed it.
    func liveInfo(for engine: VoiceLiveEngine, profile: String?) -> LiveEngineInfo {
        liveEngineInfos(for: profile).first { $0.engine == engine }
            ?? LiveEngineInfo(
                engine: engine, state: .notSetUp, summaryLine: "", detail: nil, rejectedKey: nil,
                runsOnNous: false, hasSubscription: false, hasAPIKey: false, usesChatGPTVoices: false,
                supportsSignIn: false, supportsAuthChoice: false,
                auth: "api_key", voice: engine.defaultVoice, model: engine.defaultModel, steps: []
            )
    }
}

/// The gateway's replies voice with its preview, opening the provider and voice pickers
/// (`voicePickRow`, `docs/voice.md` §6).
private struct RepliesVoiceRow: View {
    let model: BotVoiceModel
    let onOpen: () -> Void

    private var voice: String { model.voice ?? "" }
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 8) {
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                        : AnyLayout(HStackLayout(spacing: 8))
                    layout {
                        Text("Replies voice")
                            .foregroundStyle(Theme.primaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if !model.isLoading {
                            Text("\(model.provider.title) · \(model.voiceTitle)")
                                .foregroundStyle(Theme.secondaryText)
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the provider and voice")
            .accessibilityIdentifier("voice.replies")
            VoicePreviewButton(name: model.voiceTitle, state: model.previewState(voice, engine: nil)) {
                model.preview(voice, engine: nil)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .disabled(model.isLoading)
        }
        if let kind = model.previewNote(voice, engine: nil) {
            VoicePreviewNote(kind: kind, voiceName: model.voiceTitle, provider: model.provider.title) {
                model.previewAfterSaving(voice, engine: nil) { await model.setVoice(voice, for: model.providerID) }
            } access: {}
        }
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

/// A Bot's voice (`botVoice`, `botVoicePicker`): the voice it answers a call in, its voice on each
/// live engine, and its provider, voice and speed for replies and voice messages. Saved to the Bot's
/// profile on the gateway.
struct BotVoiceView: View {
    let model: BotVoiceModel
    /// This Bot's (or the gateway's) Talk, Listen and voice messages, when known.
    var setup: VoiceSetup?
    /// True in Edit Bot → Voice (exposes server-backed live voice controls for `model.profile`);
    /// false when opened as a subpage from Voice & Audio, which already shows Live Voice.
    var showsLiveVoice: Bool = true
    /// Opens this device's own settings from a Bot's page.
    var workspace: BotWorkspace?
    @AppStorage(TalkPreferences.Key.useHermesVoiceOnThisDevice) private var useHermesVoiceOnThisDevice = false
    @State private var openedEngine: VoiceLiveEngine?
    @State private var isFrontmost = true
    @State private var typedVoice = ""
    /// The provider `typedVoice` was typed for, so it's never saved as another's.
    @State private var typedFor = ""
    @FocusState private var typingVoice: Bool
    @State private var keyEntry: VoiceKeyEntry?

    var body: some View {
        Form {
            if let setup, showsLiveVoice {
                CallVoiceCard(
                    setup: setup, profile: model.profile, voiceModel: model, owner: model.title,
                    usesHermesVoiceHere: useHermesVoiceOnThisDevice, keyEntry: $keyEntry,
                    onOpenEngine: { openedEngine = $0 })
                VoiceHealthStrip(setup: setup, profile: model.profile, keyEntry: $keyEntry)
            }
            if let failure = model.failure {
                Section {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Theme.danger)
                }
            }
            if let setup, showsLiveVoice {
                VoiceCallRows(
                    setup: setup, profile: model.profile, owner: model.title, voiceModel: model,
                    usesHermesVoiceHere: useHermesVoiceOnThisDevice, backTitle: String(localized: "\(model.title)’s Voice"),
                    keyEntry: $keyEntry)
            } else if setup == nil {
                Section {
                    ForEach(BotVoiceModel.realtimeVoices) { voice in
                        VoiceChoiceRow(
                            voice: voice, kind: String(localized: "realtime"),
                            isSelected: model.realtimeVoice == voice.id,
                            preview: model.previewState(voice.id, engine: .gptLive),
                            onSelect: { Task { await model.setRealtimeVoice(voice.id) } },
                            onPreview: { model.preview(voice.id, engine: .gptLive) }
                        ) {
                            if let kind = model.previewNote(voice.id, engine: .gptLive) {
                                VoicePreviewNote(kind: kind, voiceName: voice.name, provider: VoiceLiveEngine.gptLive.title) {
                                    model.previewAfterSaving(voice.id, engine: .gptLive) {
                                        await model.setRealtimeVoice(voice.id)
                                        return model.realtimeVoice == voice.id
                                    }
                                } access: {}
                            }
                        }
                    }
                } header: {
                    Text("Realtime (Talk)")
                } footer: {
                    Text("GPT-Live plays a sample only in the voice you chose.")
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
                                VoicePreviewButton(name: typedVoiceTitle, state: model.previewState(typedVoice, engine: nil)) {
                                    model.preview(typedVoice, engine: nil)
                                }
                                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                            }
                        }
                        // The saved voice, as it is now, until the person types another.
                        .onAppear { showSavedVoice() }
                        .onChange(of: model.voice) { if !typingVoice { showSavedVoice() } }
                        .onChange(of: typingVoice) { _, typing in if !typing { saveTypedVoice() } }
                        if let kind = model.previewNote(typedVoice, engine: nil) {
                            VoicePreviewNote(kind: kind, voiceName: typedVoiceTitle, provider: model.provider.title) {
                                let voice = typedVoice
                                model.previewAfterSaving(voice, engine: nil) {
                                    await model.setVoice(voice, for: model.providerID)
                                }
                            } access: {}
                        }
                    } else {
                        NavigationLink {
                            ProviderVoicesView(model: model)
                                .settingsPage(back: String(localized: "\(model.title)’s Voice"))
                        } label: {
                            LabeledContent("Voice", value: model.voiceTitle)
                        }
                    }
                } else {
                    // One voice, so nothing to pick, but still something to hear.
                    LabeledContent("Voice") {
                        HStack(spacing: 12) {
                            Text("Default")
                            VoicePreviewButton(name: model.provider.title, state: model.previewState("", engine: nil)) {
                                model.preview("", engine: nil)
                            }
                            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        }
                    }
                    if let kind = model.previewNote("", engine: nil) {
                        VoicePreviewNote(kind: kind, voiceName: model.provider.title, provider: model.provider.title) {} access: {}
                    }
                }
                Picker("Speed", selection: Binding(get: { model.speed }, set: { value in Task { await model.setSpeed(value) } })) {
                    ForEach([0.75, 1, 1.25, 1.5], id: \.self) { value in
                        Text(ListenSpeed.label(value)).tag(value)
                    }
                }
            } header: {
                VoiceCardHeader(title: String(localized: "Replies & Voice Messages"), scope: .gateway(model.title))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Saved to \(model.title)’s profile on the gateway (tts.provider, tts.\(model.providerID).\(model.provider.voiceKey ?? "voice")).")
                    if model.direct == nil {
                        Text("Previews come from the gateway, which speaks only in the voice you chose.")
                    }
                    #if os(macOS)
                    if showsLiveVoice {
                        Text("Playback speed, transcription and sounds on this Mac are in Settings → Voice & Audio.")
                    }
                    #endif
                }
            }
            #if os(iOS)
            if showsLiveVoice, let workspace {
                Section {
                    NavigationLink {
                        VoiceSettingsView(workspace: workspace)
                            .settingsPage(back: String(localized: "\(model.title)’s Voice"))
                    } label: {
                        Text("Voice & Audio Settings")
                    }
                    .accessibilityIdentifier("voice.bot.settings")
                } footer: {
                    Text("Playback speed, transcription and sounds on this \(VoiceSetup.device).")
                }
            }
            #endif
        }
        .formStyle(.grouped)
        // An engine's page and its voices show the sign-in sheet themselves while they're open.
        .voiceSetup(setup, profile: model.profile, keyEntry: $keyEntry, showsSignIn: isFrontmost)
        .onAppear { isFrontmost = true }
        .navigationDestination(item: $openedEngine) { engine in
            if let setup {
                LiveVoiceEngineView(setup: setup, profile: model.profile, engine: engine, voiceModel: model)
                    .settingsPage(back: String(localized: "\(model.title)’s Voice"))
            }
        }
        // A key saved here or on Voice & Audio can change what previews and lists the gateway gives.
        .task(id: model.setup?.keysSaved) { await model.refreshAccessIfKeysSaved() }
        // Another provider's voice replaces the typed one.
        .onChange(of: model.providerID) { showSavedVoice() }
        .navigationTitle("\(model.title)’s Voice")
        .overlay {
            if model.isLoading { Spinner(size: .regular) }
        }
        .stopsVoicePreviews(model)
        .onDisappear {
            isFrontmost = false
            saveTypedVoice()
        }
    }

    /// The typed voice's name, or the saved one's while the field is empty.
    private var typedVoiceTitle: String {
        let typed = typedVoice.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? model.voiceTitle : typed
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

/// The provider's voices, each with a preview (`docs/voice.md` §6).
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
                        preview: model.previewState(voice.id, engine: nil),
                        onSelect: { Task { await model.setVoice(voice.id, for: model.providerID) } },
                        onPreview: { model.preview(voice.id, engine: nil) }
                    ) {
                        if let kind = model.previewNote(voice.id, engine: nil) {
                            VoicePreviewNote(kind: kind, voiceName: voice.name, provider: model.provider.title) {
                                model.previewAfterSaving(voice.id, engine: nil) {
                                    await model.setVoice(voice.id, for: model.providerID)
                                }
                            } access: {}
                        }
                    }
                }
            } footer: {
                if model.direct == nil {
                    Text("Previews come from the gateway, which speaks only in the voice you chose.")
                }
            }
        }
        .navigationTitle("Voice")
        .stopsVoicePreviews(model)
    }
}

/// A voice to pick (`voiceRow`, `voiceRowSelected`): a radio, its name and character, a
/// preview button, and under them why that preview said nothing.
private struct VoiceChoiceRow<Note: View>: View {
    let voice: BotVoiceModel.Voice
    let kind: String
    let isSelected: Bool
    /// Nil while the voices are still loading.
    let preview: BotVoiceModel.PreviewState?
    let onSelect: () -> Void
    let onPreview: () -> Void
    @ViewBuilder let note: Note

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            choice
            note
        }
    }

    private var choice: some View {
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
            if let preview {
                VoicePreviewButton(name: voice.name, state: preview, action: onPreview)
                    // The radio and this button stop growing at the first accessibility size, so
                    // the name keeps its room and never breaks inside a word.
                    .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
    }
}

/// Why a voice's preview said nothing, and what makes it play, right under it.
private struct VoicePreviewNote<Access: View>: View {
    let kind: BotVoiceModel.PreviewNote.Kind
    let voiceName: String
    let provider: String
    let onChoose: () -> Void
    @ViewBuilder let access: Access

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch kind {
            case .chooseFirst:
                text(String(localized: "\(provider) plays only the voice you chose."))
                Button("Choose \(voiceName) and Play", action: onChoose)
            case .setUpFirst:
                text(String(localized: "Set up \(provider) to hear this voice."))
                access
            case .problem(let problem):
                text(problem)
            }
        }
        .font(.subheadline)
        // Each button takes its own taps instead of the whole row.
        .buttonStyle(.borderless)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func text(_ words: String) -> some View {
        Text(words)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { AccessibilityNotification.Announcement(words).post() }
    }
}

/// A voice row's play or stop button: Play, a spinner while the voice is on its way, and Stop
/// beside moving sound bars while it speaks. Its own view, so its size follows the capped text size.
private struct VoicePreviewButton: View {
    let name: String
    let state: BotVoiceModel.PreviewState
    /// The call voice card's: larger, and filled while it waits to be pressed.
    var isProminent = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused
    /// Grows with the text, from 34 pt at the default size.
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 34

    private var isOn: Bool { state != .idle }

    var body: some View {
        HStack(spacing: 10) {
            if state == .playing {
                Image(systemName: "waveform")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .symbolEffect(
                        .variableColor.iterative,
                        isActive: !reduceMotion && !motionPaused && !PowerState.shared.isLowPower)
                    .accessibilityHidden(true)
            } else if state == .loading {
                Spinner()
            }
            Button(action: action) {
                Image(systemName: isOn ? "stop.fill" : "play.fill")
                    .font((isProminent ? Font.body : .caption2).weight(.bold))
                    .foregroundStyle(isOn || isProminent ? Theme.inkForeground : Theme.primaryText)
                    .frame(width: isProminent ? size * 1.3 : size, height: isProminent ? size * 1.3 : size)
                    .background(isOn || isProminent ? Theme.ink : Theme.controlFill, in: Circle())
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel(isOn ? "Stop preview" : "Preview \(name)")
            .accessibilityValue(state == .loading ? Text("Loading") : Text(verbatim: ""))
        }
    }
}

private extension View {
    /// A preview ends with its page, and when the app leaves the screen.
    func stopsVoicePreviews(_ model: BotVoiceModel?) -> some View {
        modifier(StopsVoicePreviews(model: model))
    }
}

private struct StopsVoicePreviews: ViewModifier {
    let model: BotVoiceModel?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onDisappear { model?.leavePreviews() }
            .onChange(of: scenePhase) { if scenePhase == .background { model?.leavePreviews() } }
    }
}

/// Edit Bot → Voice.
struct BotVoiceRow: View {
    let roster: BotRoster
    let profile: String
    let title: String
    var workspace: BotWorkspace?
    @AppStorage(TalkPreferences.Key.useHermesVoiceOnThisDevice) private var useHermesVoiceOnThisDevice = false
    @State private var model: BotVoiceModel?

    /// The voice that answers the Bot's calls, or its GPT-Live voice until the gateway says.
    private func callVoiceTitle(_ model: BotVoiceModel) -> String {
        guard let setup = workspace.map(VoiceSetup.of) else { return model.realtimeTitle }
        let call = CallVoice(setup: setup, profile: profile, model: model, usesHermesVoiceHere: useHermesVoiceOnThisDevice)
        switch call.plan.answers {
        case .live, .hermesVoice: return call.name
        case .checking, .unknown: return model.realtimeTitle
        }
    }

    var body: some View {
        if let model {
            NavigationLink {
                BotVoiceView(model: model, setup: workspace.map(VoiceSetup.of), workspace: workspace)
            } label: {
                LabeledContent("Voice", value: model.isLoading ? "" : callVoiceTitle(model))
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

/// Talk, Listen and voice messages on this gateway or Bot, folded into one line while they're all
/// ready (`voiceHealthStrip`, Mac `macVoiceHealthRow`; `docs/voice.md` §6 and §6.1). When one falls
/// back it opens on its own: its state, what it falls back to, the fix the app can make (a sign-in,
/// a key, a voice), how to set it up elsewhere, and Check Again.
private struct VoiceHealthStrip: View {
    let setup: VoiceSetup
    var profile: String?
    /// The key the person is adding: its sheet hangs off the page (`voiceSetup(_:profile:keyEntry:)`).
    @Binding var keyEntry: VoiceKeyEntry?
    /// Choose a Voice…: the page with the provider and voice pickers; `nil` when they're on this one.
    var onChooseVoice: (() -> Void)?

    /// Open or folded by the person; `nil` follows the statuses.
    @State private var opened: Bool?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let health = VoiceSetupHealth(setup.statuses(for: profile))
        let isOpen = opened ?? !health.attention.isEmpty
        Section {
            summary(health, isOpen: isOpen)
            if isOpen {
                ForEach(health.attention + health.pending) { status in
                    rows(for: status)
                }
                if health.isAllReady {
                    ForEach(health.ready) { VoiceStatusText(status: $0) }
                } else {
                    SetupCheckButton(check: { await setup.recheck(profile: profile) })
                        .accessibilityIdentifier("voice.health.check")
                    if let line = health.readyLine {
                        Label(line, systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
            }
        }
        // Once everything works again the strip folds by itself.
        .onChange(of: health.isAllReady) { opened = nil }
    }

    private func summary(_ health: VoiceSetupHealth, isOpen: Bool) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : Theme.snappy) { opened = !isOpen }
        } label: {
            HStack(spacing: 10) {
                if let symbol = health.state.symbol {
                    Image(systemName: health.isAllReady ? "checkmark.circle.fill" : symbol)
                        .foregroundStyle(health.isAllReady ? Theme.success : health.state.needsAttention ? Theme.warning : Theme.secondaryText)
                        .accessibilityHidden(true)
                }
                Text(health.headline)
                    .font(health.isAllReady ? .subheadline : .subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
                    // An animation reaches this label even when the tap sets none, so Reduce Motion
                    // has to stop it here too.
                    .animation(reduceMotion ? nil : Theme.snappy, value: isOpen)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Setup, \(health.headline)")
        .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
        .accessibilityIdentifier("voice.health")
    }

    @ViewBuilder
    private func rows(for status: SetupStatus) -> some View {
        VoiceStatusText(status: status)
        if status.state != .checking {
            if let info = signInInfo(for: status) {
                LiveVoiceAccessButtons(setup: setup, profile: profile, info: info, keyEntry: $keyEntry)
            } else if let setupFix = status.fix, let fix = fix(for: status) {
                Button(setupFix.title, action: fix)
            }
        }
        if status.showsSteps {
            SetupSteps(steps: status.steps)
                .padding(.vertical, 4)
        }
        if status.showsDocs, let docs = status.docs {
            SetupDocsLink(url: docs)
        }
    }

    private static func feature(of status: SetupStatus) -> String {
        status.id.split(separator: "@").first.map(String.init) ?? status.id
    }

    /// Talk's missing access is the engine's: its sign-in as well as its key.
    private func signInInfo(for status: SetupStatus) -> LiveEngineInfo? {
        guard let fix = status.fix, fix != .openSettings, fix != .linkBotMode,
              ["voice.talk", "voice.call"].contains(Self.feature(of: status)),
              setup.liveStatus(for: profile)?.listsEngines == true else { return nil }
        let engine = VoiceLiveEngine(rawValue: setup.liveConfig(for: profile).voiceChatMode)
            ?? setup.liveStatus(for: profile)?.engine ?? .gptLive
        return setup.liveInfo(for: engine, profile: profile)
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
        switch Self.feature(of: status) {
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

/// One voice feature's state, what it does now and what it falls back to, in the strip.
private struct VoiceStatusText: View {
    let status: SetupStatus

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        VStack(alignment: .leading, spacing: 4) {
            layout {
                Text(status.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SetupStateLabel(state: status.state)
            }
            if let detail = status.detail {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(status.state == .ready ? Theme.secondaryText : Theme.primaryText)
            }
            if let fallback = status.fallback {
                Text(fallback)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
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
    /// The key sheet, optional device-code OAuth sheet and setup check for a page with `VoiceHealthStrip`.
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
