import HermesKit
import SwiftUI

/// Settings → Setup (`docs/setup.md` §3): every feature that needs something configured on this
/// gateway or this device, with its state. Each row opens the feature's own page, or its setup
/// page with the fix and the steps; on the Mac a row also offers its fix.
struct SetupOverviewView: View {
    let workspace: BotWorkspace
    @State private var device = DeviceSetup.shared
    /// `-HERMES_SETTINGS_SETUP <id>` opens one feature (screenshots).
    @State private var opened: String? = DebugFlags.setupFeature
    @State private var editing: BotConfiguration?
    @State private var choosingProvider = false
    /// Whether this page is the one in front: a pushed feature page shows a failed fix itself.
    @State private var inFront = false

    private var setup: SetupCenter { workspace.setup }

    private var fixes: SetupFixes {
        SetupFixes(workspace: workspace, editGateway: { editing = workspace.bot }, chooseProvider: { choosingProvider = true })
    }

    var body: some View {
        Form {
            #if os(macOS)
            // In the page: in the window's toolbar it would sit among the Settings tabs.
            Section {
                HStack {
                    Text(setup.summary)
                        .foregroundStyle(Theme.secondaryText)
                    Spacer()
                    checkAgain
                }
            }
            #endif
            Section {
                ForEach(setup.hermesStatuses) { row($0) }
            } header: {
                Text("Hermes on \(workspace.bot.name)")
            }
            Section("Features") {
                // Bot Mode waits for the person (a sign-in, the wrong address): the card with why
                // and its one fix, above its row (`docs/errors.md` §7.2).
                if case .stopped(let problem) = setup.facts.botMode, problem.emphasis == .needsYou,
                   let roster = workspace.roster {
                    ProblemHost(problem: problem, make: { problem in
                        roster.problemPresenter(for: problem) { action in
                            switch action {
                            case .retry, .tryAgain, .checkAgain: Task { await setup.checkAgain() }
                            default: editing = workspace.bot
                            }
                        }
                    }) { ProblemCard(presenter: $0) }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
                ForEach(setup.featureStatuses) { row($0) }
            }
            Section {
                ForEach(setup.deviceReachStatuses) { row($0) }
            } header: {
                Text("Reaching You")
            }
            Section("Voice & Audio") {
                ForEach(workspace.voiceSetup.setupStatuses) { row($0) }
            }
            Section {
                ForEach(device.statuses) { row($0) }
            } header: {
                Text("On This Device")
            } footer: {
                Text("Hermes asks for each permission the first time a feature needs it.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Setup")
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { checkAgain }
        }
        #endif
        .onAppear { inFront = true }
        .onDisappear { inFront = false }
        // Again when Bot Mode connects or drops: most reads go through it.
        .task(id: workspace.roster?.isConnected) { await setup.check() }
        #if os(iOS)
        .refreshable { await setup.checkAgain() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            // Back from Settings: a permission may have changed.
            device.refresh()
        }
        #endif
        .sheet(item: $editing) { bot in
            NavigationStack {
                BotEditorView(mode: .edit(bot)) { editing = nil }
            }
            #if os(macOS)
            .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
            #endif
        }
        .sheet(isPresented: $choosingProvider) {
            SetupFlowView(workspace: workspace, startAt: .model, modelOnly: true) {
                choosingProvider = false
                Task { await setup.check() }
            }
            #if os(macOS)
            .frame(width: 560, height: 680)
            #endif
        }
        .alert("Couldn't Change It", isPresented: Binding(get: { inFront && setup.fixError != nil }, set: { if !$0 { setup.fixError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(setup.fixError ?? "")
        }
        .navigationDestination(item: $opened) { id in
            // Its back button even while the row isn't there (yet, or any more): the system one
            // would squeeze the Mac's Settings tabs. Not an empty Group, which takes no modifiers.
            ZStack {
                Color.clear
                if let status = setup.allStatuses.first(where: { $0.id == id }) {
                    page(status)
                }
            }
            .settingsPage(back: String(localized: "Setup"))
        }
    }

    /// Check Again (⌘R on the Mac): dimmed through the first check, when every row already says
    /// Checking…; a later check shows the spinner in its place (`docs/setup.md` §3).
    @ViewBuilder
    private var checkAgain: some View {
        let spinning = setup.checkPhase.showsSpinner
        let button = Button("Check Again", systemImage: "arrow.clockwise") {
            Task { await setup.checkAgain() }
        }
        .disabled(!setup.checkPhase.canCheck)
        #if os(macOS)
        // The button keeps its place under the spinner, so the summary row keeps its height.
        button
            .cardButton()
            .help("Check everything again (⌘R)")
            .opacity(spinning ? 0 : 1)
            .accessibilityHidden(spinning)
            .overlay {
                if spinning {
                    Spinner()
                        .accessibilityLabel("Checking")
                }
            }
        #else
        if spinning {
            Spinner()
                .accessibilityLabel("Checking")
        } else {
            button
        }
        #endif
    }

    private func row(_ status: SetupStatus) -> some View {
        SetupRow(
            status, symbol: Self.symbol(for: status.id), fix: rowFix(for: status),
            confirm: fixes.confirmation(for: status), open: { opened = status.id }
        ) {
            destination(status)
        }
    }

    /// The fix a row offers: the one the app makes itself, or, where the feature's own page
    /// makes it (notifications, widgets, voice), that page. Transcription's key and switch live
    /// with Voice & Audio, so its row offers none and its page shows the steps.
    private func rowFix(for status: SetupStatus) -> (() -> Void)? {
        if status.id == VoiceSetupRules.id("transcription", profile: nil) { return nil }
        if let fix = fixes.action(for: status) { return fix }
        switch status.id {
        case SetupCenter.notificationsID, SetupCenter.widgetsID:
            return { opened = status.id }
        case let id where id.hasPrefix(VoiceSetupRules.prefix):
            return { opened = status.id }
        default:
            return nil
        }
    }

    private func destination(_ status: SetupStatus) -> some View {
        page(status).settingsPage(back: String(localized: "Setup"))
    }

    @ViewBuilder
    private func page(_ status: SetupStatus) -> some View {
        switch status.id {
        #if HERMES_PUSH
        case SetupCenter.notificationsID:
            NotificationSettingsView()
        #endif
        case SetupCenter.widgetsID:
            AppPluginSetupPage(workspace: workspace, plugin: .widgets)
        case VoiceSetupRules.id("talk", profile: nil):
            LiveVoiceSetupPage(workspace: workspace)
        case let id where id.hasPrefix(VoiceSetupRules.prefix):
            VoiceSettingsView(workspace: workspace)
        default:
            SetupFeaturePage(workspace: workspace, id: status.id)
        }
    }

    static func symbol(for id: String) -> String {
        switch id {
        case GatewaySetup.ID.access: "lock.shield"
        case GatewaySetup.ID.botMode: "person.2"
        case GatewaySetup.ID.relay: "bubble.left.and.bubble.right"
        case GatewaySetup.ID.hermes: "server.rack"
        case GatewaySetup.ID.priority: "gauge.with.dots.needle.67percent"
        case GatewaySetup.ID.models: "cpu"
        case GatewaySetup.ID.memory: "brain"
        case GatewaySetup.ID.passwords: "key"
        case GatewaySetup.ID.browser: "safari"
        case GatewaySetup.ID.search: "magnifyingglass"
        case GatewaySetup.ID.checkpoints: "arrow.uturn.backward"
        case GatewaySetup.ID.tasks: "clock"
        case GatewaySetup.ID.projects: "folder"
        case GatewaySetup.ID.board: "rectangle.split.3x1"
        case GatewaySetup.ID.groupChats: "bubble.left.and.bubble.right"
        case GatewaySetup.ID.botReplies: "arrowshape.turn.up.left.2"
        case GatewaySetup.ID.botScreen: "desktopcomputer"
        case GatewaySetup.ID.learned: "sparkles"
        case GatewaySetup.ID.skills: "power"
        case SetupCenter.notificationsID: "bell.badge"
        case SetupCenter.widgetsID: "square.grid.2x2"
        case VoiceSetupRules.id("talk", profile: nil): "waveform.circle.fill"
        case VoiceSetupRules.id("listen", profile: nil): "speaker.wave.2"
        case VoiceSetupRules.id("messages", profile: nil): "waveform.and.mic"
        case VoiceSetupRules.id("transcription", profile: nil): "captions.bubble"
        case VoiceSetupRules.id("wake", profile: nil): "ear"
        case DeviceSetup.ID.microphone: "mic"
        case DeviceSetup.ID.camera: "camera"
        case DeviceSetup.ID.photos: "photo.on.rectangle"
        case DeviceSetup.ID.deviceOwner: "faceid"
        case DeviceSetup.ID.hiddenSuggestions: "icloud"
        default: "gearshape"
        }
    }
}

/// One feature's setup page: its section, with the fix wired to what the app can do for it.
/// It reads the status live, so the page follows a fix or a reconnect.
private struct SetupFeaturePage: View {
    let workspace: BotWorkspace
    let id: String
    @State private var editing: BotConfiguration?
    @State private var choosingProvider = false

    private var setup: SetupCenter { workspace.setup }
    private var status: SetupStatus? {
        guard var status = setup.allStatuses.first(where: { $0.id == id }) else { return nil }
        // Chats on the gateway's page says the reason as a sentence (`docs/setup.md` §4.25).
        if id == GatewaySetup.ID.relay, status.state != .checking, let detail = GatewaySetup.relayPageDetail(setup.facts) {
            status.detail = detail
        }
        return status
    }

    private var fixes: SetupFixes {
        SetupFixes(workspace: workspace, editGateway: { editing = workspace.bot }, chooseProvider: { choosingProvider = true })
    }

    var body: some View {
        Form {
            if let status {
                SetupSection(status, showsTitle: false, check: { await setup.checkAgain() }, fix: fixes.action(for: status), confirm: fixes.confirmation(for: status)) {
                    if status.id == GatewaySetup.ID.memory, workspace.roster?.isConnected == true {
                        #if os(macOS)
                        // The Mac has a Memory tab; the phone's Memory screen would add its menu
                        // to the Settings tabs' toolbar.
                        Button("Open the Memory Tab") {
                            UserDefaults.standard.set("memory", forKey: MacSettingsView.paneKey)
                        }
                        #else
                        MemorySettingsRow(workspace: workspace)
                        #endif
                    }
                    if status.id == GatewaySetup.ID.passwords, workspace.roster?.isConnected == true {
                        #if os(macOS)
                        Button("Open the Passwords Tab") {
                            UserDefaults.standard.set("passwords", forKey: MacSettingsView.paneKey)
                        }
                        #else
                        PasswordsSettingsRow(workspace: workspace)
                        #endif
                    }
                    if status.id == GatewaySetup.ID.browser, workspace.roster?.isConnected == true {
                        #if os(macOS)
                        Button("Open Apps & Tools") {
                            UserDefaults.standard.set("apps", forKey: MacSettingsView.paneKey)
                        }
                        #else
                        BrowserSettingsRow(workspace: workspace)
                        #endif
                    }
                    #if os(macOS)
                    if status.id == GatewaySetup.ID.priority, setup.isRaisingPriority {
                        Label {
                            Text("Restarting Hermes's services")
                        } icon: {
                            Spinner()
                        }
                    }
                    #endif
                    if status.id == GatewaySetup.ID.hermes || status.id == GatewaySetup.ID.botReplies,
                       let job = setup.currentJob(.update) {
                        GatewayJobView(job: job, setup: setup,
                                       sectionShowsRefusal: status.id == GatewaySetup.ID.hermes)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(status?.title ?? "")
        // Its own check too: a page opened straight away (or left open) follows Bot Mode coming up.
        .task(id: workspace.roster?.isConnected) { await setup.check() }
        .alert("Couldn't Change It", isPresented: Binding(get: { setup.fixError != nil }, set: { if !$0 { setup.fixError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(setup.fixError ?? "")
        }
        .sheet(item: $editing) { bot in
            NavigationStack {
                BotEditorView(mode: .edit(bot)) { editing = nil }
            }
            #if os(macOS)
            .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
            #endif
        }
        .sheet(isPresented: $choosingProvider) {
            SetupFlowView(workspace: workspace, startAt: .model, modelOnly: true) {
                choosingProvider = false
                Task { await setup.check() }
            }
            #if os(macOS)
            .frame(width: 560, height: 680)
            #endif
        }
    }
}

/// The fixes Setup makes itself (`docs/setup.md` §1.2), for the overview's rows and the
/// feature pages alike. The views that hold the sheets say how to open them.
struct SetupFixes {
    let workspace: BotWorkspace
    let editGateway: () -> Void
    let chooseProvider: () -> Void

    private var setup: SetupCenter { workspace.setup }

    func confirmation(for status: SetupStatus) -> SetupConfirmation? {
        switch status.id {
        case GatewaySetup.ID.groupChats:
            .turnOffIsolation
        case GatewaySetup.ID.priority:
            .runAtFullPriority
        case GatewaySetup.ID.hermes, GatewaySetup.ID.botReplies:
            // On a Mac it says the update resets priority, and that the app offers it back.
            SetupConfirmation(
                title: String(localized: "Update Hermes on \(workspace.bot.name)?"),
                message: GatewaySetup.updateConfirmation(setup.facts),
                action: String(localized: "Update")
            )
        default:
            nil
        }
    }

    func action(for status: SetupStatus) -> (() -> Void)? {
        guard let fix = status.fix else { return nil }
        switch fix.action {
        case .linkBotMode, .signIn, .editAccess:
            return editGateway
        case .openSettings:
            return DeviceSetup.shared.fix(for: status.id) ?? { DeviceSetup.openSettings(.app) }
        default:
            switch status.id {
            case GatewaySetup.ID.models: return chooseProvider
            case GatewaySetup.ID.checkpoints: return { Task { await setup.turnOnCheckpoints() } }
            case GatewaySetup.ID.board: return { Task { await setup.turnOnBoard() } }
            case GatewaySetup.ID.learned: return { Task { await setup.turnOnTidying() } }
            case GatewaySetup.ID.groupChats: return { Task { await setup.turnOffTurnIsolation() } }
            case GatewaySetup.ID.hermes, GatewaySetup.ID.botReplies:
                return {
                    if setup.updateHermes() == nil { setup.fixError = SetupCenter.needsBotModeToUpdate }
                }
            #if os(macOS)
            case GatewaySetup.ID.priority: return { setup.runAtFullPriority() }
            #endif
            default: return nil
            }
        }
    }
}

/// Settings → Setup → Talk (`setupLiveVoicePage`, `ipadSetupLiveVoice`, `macSetupLiveVoice`;
/// `docs/setup.md` §4.16): summary, Open Voice & Audio, Check Again, Learn More, then prerequisite
/// checks (Bot Mode, Hermes version, Live voice mode, each live engine in Auto order, Microphone).
private struct LiveVoiceSetupPage: View {
    let workspace: BotWorkspace
    @State private var keyEntry: VoiceKeyEntry?
    @State private var editing: BotConfiguration?
    @State private var device = DeviceSetup.shared
    @Environment(\.dynamicTypeSize) private var typeSize

    private var voiceSetup: VoiceSetup { workspace.voiceSetup }
    private var live: VoiceLiveStatus? { voiceSetup.liveStatus(for: nil) }
    private var config: LiveVoiceConfig { voiceSetup.liveConfig(for: nil) }
    private var talkStatus: SetupStatus? { voiceSetup.status("talk", profile: nil) }

    var body: some View {
        Form {
            summarySection
            prerequisitesSection
            enginesSection
            microphoneSection
        }
        .formStyle(.grouped)
        .navigationTitle("Talk")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .voiceSetup(voiceSetup, profile: nil, keyEntry: $keyEntry, showsSignIn: true)
        .sheet(item: $editing) { bot in
            NavigationStack {
                BotEditorView(mode: .edit(bot)) { editing = nil }
            }
            #if os(macOS)
            .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
            #endif
        }
        .task(id: workspace.roster?.isConnected) {
            device.refresh()
            await voiceSetup.checkSetup()
        }
    }

    @ViewBuilder private var summarySection: some View {
        Section {
            if let status = talkStatus {
                VStack(alignment: .leading, spacing: 6) {
                    SetupStateLabel(state: status.state)
                    if let detail = status.detail {
                        Text(detail)
                            .font(.subheadline)
                            .foregroundStyle(Theme.primaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let fallback = status.fallback {
                        Text(fallback)
                            .font(.subheadline)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
            #if os(macOS)
            Button("Open Voice & Audio") {
                UserDefaults.standard.set("voice", forKey: MacSettingsView.paneKey)
            }
            #else
            NavigationLink {
                VoiceSettingsView(workspace: workspace)
                    .settingsPage(back: String(localized: "Talk"))
            } label: {
                Label("Open Voice & Audio", systemImage: "waveform")
            }
            #endif
            SetupCheckButton {
                device.refresh()
                await voiceSetup.recheck(profile: nil)
            }
            SetupDocsLink(url: VoiceSetupRules.talkDocs)
        }
    }

    @ViewBuilder private var prerequisitesSection: some View {
        let botModeConnected = workspace.roster?.isConnected == true
        let hasLiveStatus = live != nil
        let statusError = voiceSetup.liveStatusError(for: nil)
        let routeMissing = voiceSetup.isLiveRouteMissing(for: nil)
        let botModeRowState: SetupStatus.State = {
            if !botModeConnected { return .notSetUp }
            if hasLiveStatus { return .ready }
            if routeMissing { return .notSetUp }
            return .unknown
        }()
        let botModeRowDetail: String = {
            if !botModeConnected {
                return String(localized: "Live voice calls run through Bot Mode. Talk uses Hermes Voice without it.")
            }
            if hasLiveStatus {
                return String(localized: "Connected; live voice status answered.")
            }
            if routeMissing {
                return String(localized: "This gateway didn’t answer live voice status. Update Hermes Agent.")
            }
            if let statusError {
                return String(localized: "Couldn’t check live voice status: \(statusError)")
            }
            return String(localized: "Checking live voice status…")
        }()
        Section("Prerequisites") {
            // Bot Mode (`person.2`)
            SetupCheckRow(
                symbol: "person.2",
                title: String(localized: "Bot Mode"),
                state: botModeRowState,
                detail: botModeRowDetail
            ) {
                if !botModeConnected {
                    Button("Set Up Bot Mode…") { editing = workspace.bot }
                } else if routeMissing {
                    SetupSteps(steps: [.updateHermes, .restartGateway])
                } else if statusError != nil {
                    SetupCheckButton { await voiceSetup.recheck(profile: nil) }
                }
            }

            // Hermes version / release support (`server.rack`)
            if let live {
                let observedNoRelease = live.engines[.gptLive]?.runsOnNous == true
                    && voiceSetup.liveReleaseSupport(for: nil) == false
                let versionState: SetupStatus.State = (live.listsEngines && !observedNoRelease) ? .ready : .limited
                let versionDetail: String = if !live.listsEngines {
                    String(localized: "Update Hermes for more voices (Grok Voice, Gemini Live, ElevenLabs) and hang-up release.")
                } else if observedNoRelease {
                    String(localized: "Calls work, but Nous-credit calls need Hermes 1.0.4 or later to end sessions on hang-up.")
                } else {
                    String(localized: "Supports all four live voice engines.")
                }
                SetupCheckRow(
                    symbol: "server.rack",
                    title: String(localized: "Hermes version"),
                    state: versionState,
                    detail: versionDetail
                ) {
                    if versionState != .ready {
                        SetupSteps(steps: [.updateHermes, .restartGateway])
                    }
                }
            }

            // Live voice mode (`slider.horizontal.3`)
            if let live {
                let modeState: SetupStatus.State = {
                    if live.selected == "chained" || (!live.listsEngines && live.mode == "chained") || (live.engine == nil && live.available) { return .notSetUp }
                    if live.isLive { return .ready }
                    return .limited
                }()
                let modeDetail: String = {
                    if live.selected == "chained" || (!live.listsEngines && live.mode == "chained") {
                        return String(localized: "Set to Hermes Voice (chained).")
                    }
                    if live.listsEngines, live.selected == "auto" {
                        return live.isLive
                            ? String(localized: "Auto · \(live.engine?.title ?? "")")
                            : String(localized: "Auto, with no engine ready yet. Falls back to Hermes Voice.")
                    }
                    return live.engine?.title ?? live.mode
                }()
                SetupCheckRow(
                    symbol: "slider.horizontal.3",
                    title: String(localized: "Live voice mode"),
                    state: modeState,
                    detail: modeDetail
                ) {
                    Picker("Mode", selection: Binding(
                        get: {
                            live.listsEngines
                                ? config.voiceChatMode
                                : (config.voiceChatMode == "chained" ? "chained" : VoiceLiveEngine.gptLive.rawValue)
                        },
                        set: { value in Task { await voiceSetup.setVoiceChatMode(value, profile: nil) } }
                    )) {
                        if live.listsEngines {
                            Text("Auto").tag("auto")
                        }
                        Text("GPT-Live").tag(VoiceLiveEngine.gptLive.rawValue)
                        if live.listsEngines {
                            Text("Grok Voice").tag(VoiceLiveEngine.grokLive.rawValue)
                            Text("Gemini Live").tag(VoiceLiveEngine.geminiLive.rawValue)
                            Text("ElevenLabs").tag(VoiceLiveEngine.elevenLabsLive.rawValue)
                        }
                        Text("Hermes Voice").tag("chained")
                    }
                    if modeState != .ready {
                        SetupCommand(command: live.listsEngines
                                     ? "hermes config set voice.voice_chat_mode auto"
                                     : "hermes config set voice.voice_chat_mode gpt-live")
                    }
                }
            }
        }
    }

    @ViewBuilder private var enginesSection: some View {
        let infos = voiceSetup.liveEngineInfos(for: nil)
        if !infos.isEmpty {
            Section("Engines") {
                ForEach(infos) { info in
                    SetupCheckRow(
                        symbol: "waveform",
                        title: info.engine.title,
                        state: info.state,
                        detail: info.detail ?? info.summaryLine
                    ) {
                        if info.supportsSignIn, let provider = info.engine.signInProvider, let signInTitle = info.engine.signInButtonTitle {
                            let busy = voiceSetup.signingInProvider == provider
                            Button {
                                Task { await voiceSetup.signIn(provider: provider, profile: nil) }
                            } label: {
                                HStack(spacing: 6) {
                                    if busy { Spinner() }
                                    Text(busy ? String(localized: "Signing In…") : signInTitle)
                                }
                                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
                            }
                            .disabled(voiceSetup.signingInProvider != nil)
                        }
                        let keyName = info.rejectedKey ?? info.engine.primaryEnvKey
                        let keyTitle = info.rejectedKey != nil
                            ? String(localized: "Replace \(keyName)…")
                            : info.engine.addKeyButtonTitle
                        Button {
                            keyEntry = VoiceKeyEntry(
                                name: keyName,
                                profile: nil,
                                engine: info.engine,
                                destination: voiceSetup.destination(for: nil)
                            )
                        } label: {
                            Text(keyTitle)
                                .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : nil, alignment: .leading)
                        }
                        if info.state != .ready {
                            SetupSteps(steps: info.steps)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private var microphoneSection: some View {
        let mic = device.microphoneStatus
        Section("On This \(VoiceSetup.device)") {
            SetupCheckRow(
                symbol: "mic",
                title: mic.title,
                state: mic.state,
                detail: mic.detail ?? ""
            ) {
                if mic.state != .ready {
                    Button("Open Settings") { DeviceSetup.openSettings(.microphone) }
                }
            }
        }
    }
}

/// One prerequisite or engine check row on `LiveVoiceSetupPage` (`setupRowLiveEngine` /
/// `setupRowLiveEngineMac`).
private struct SetupCheckRow<Actions: View>: View {
    let symbol: String
    let title: String
    let state: SetupStatus.State
    let detail: String
    @ViewBuilder var actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: symbol)
                            .foregroundStyle(Theme.secondaryText)
                            .accessibilityHidden(true)
                        Text(title)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                    }
                    SetupStateLabel(state: state)
                }
            } else {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 20)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    SetupStateLabel(state: state)
                }
            }
            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actions
        }
        .padding(.vertical, 2)
    }
}

/// Settings → Hermes on <gateway> → Setup: "2 things to set up".
struct SetupSettingsRow: View {
    let workspace: BotWorkspace

    var body: some View {
        NavigationLink {
            SetupOverviewView(workspace: workspace)
        } label: {
            HStack(spacing: 12) {
                GlyphTile(symbol: "checklist", ink: true, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Setup").foregroundStyle(Theme.primaryText)
                    Text(workspace.setup.summary)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
        }
        .task(id: workspace.roster?.isConnected) { await workspace.setup.check() }
        .accessibilityHint("What on this gateway and this device needs setting up")
    }
}
