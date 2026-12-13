import HermesKit
import HermesPush
import SwiftUI
#if os(iOS)
import ActivityKit
import LocalAuthentication
#endif

/// Settings → Notifications (`settingsNotifications`, `settingsNotificationsOff`,
/// `macSettingsNotifications`). The gateway decides what to send, so changes sync to every gateway
/// this device is registered with.
struct NotificationSettingsView: View {
    @Environment(AppModel.self) private var app
    @Bindable private var push = PushCenter.shared
    /// Set Up Push, presented here: this page is often inside a sheet already (Settings on iPhone).
    @State private var setupGateway: SetupGateway?
    /// The push plugin's page, for Update on a gateway whose plugin answers in an older way.
    @State private var updatingPlugin: SetupGateway?

    private static var badgeTitle: LocalizedStringKey {
        #if os(macOS)
        "Dock Badge"
        #else
        "App Icon Badge"
        #endif
    }

    struct SetupGateway: Identifiable {
        let id: UUID
    }

    var body: some View {
        Form {
            if push.isDenied {
                Section { deniedCard }
            } else if push.authorization == .notDetermined {
                Section {
                    Button("Turn On Notifications") {
                        Task { await push.requestAuthorization() }
                    }
                    .inkFilledButton()
                    .frame(maxWidth: .infinity)
                } footer: {
                    Text("Hermes asks when it first needs you. You can also turn notifications on here.")
                }
            }

            Section {
                Toggle(isOn: $push.preferences.approvals) {
                    Text("Approvals and questions")
                    Text("Time Sensitive, so they reach you through a Focus.")
                }
                Toggle("Passwords and sign-ins", isOn: $push.preferences.passwords)
            } header: {
                Text("Needs you")
            } footer: {
                if push.timeSensitive == .disabled {
                    // `docs/setup.md` §4.13 and `docs/errors.md` §13.1 push.timeSensitive: off in
                    // the system, so a Focus holds them back. The fix is in the system's settings.
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Hermes is paused until someone answers these. Time Sensitive is off for Hermes in \(Self.systemSettingsName), so a Focus holds them back.")
                        Button("Open \(Self.systemSettingsName)") { push.openSystemSettings() }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.ink)
                            .accessibilityIdentifier("notifications.timeSensitive.open")
                    }
                } else {
                    Text("Hermes is paused until someone answers these.")
                }
            }
            .disabled(push.isDenied)

            Section("While you’re away") {
                Toggle(isOn: $push.preferences.replies) {
                    Text("Replies")
                    #if os(macOS)
                    Text("When a turn that ran over 30 seconds finishes, and Hermes isn’t the active window.")
                    #else
                    Text("When a turn that ran over 30 seconds finishes, or one you started and then left.")
                    #endif
                }
                Picker("Scheduled tasks", selection: $push.preferences.tasks) {
                    Text("All").tag(PushPreferences.Tasks.all)
                    Text("Failures Only").tag(PushPreferences.Tasks.failures)
                    Text("Off").tag(PushPreferences.Tasks.off)
                }
                Picker("Bots and group chats", selection: $push.preferences.bots) {
                    Text("All").tag(PushPreferences.Bots.all)
                    Text("Mentions").tag(PushPreferences.Bots.mentions)
                    Text("Off").tag(PushPreferences.Bots.off)
                }
            }
            .disabled(push.isDenied)
            #if os(iOS)
            .pickerStyle(.navigationLink)
            #endif

            #if os(iOS)
            Section {
                Toggle(isOn: $push.preferences.showsText) {
                    Text("Show Message Text")
                    Text("The reply, question or command itself. Off, a notification says only what happened (“Reply ready on \(sampleGateway)”).")
                }
                Toggle(isOn: $push.preferences.liveActivity) {
                    Text("Live Activity")
                    Text(Self.lockScreen.liveActivity)
                }
                // A Bot's Board card starts its own Live Activity by push, Hermes open or not
                // (`docs/notifications.md` §4.3). Off, no gateway gets a push-to-start token.
                Toggle(isOn: $push.preferences.boardWork) {
                    Text("Board work")
                    Text("Starts one when a Bot picks up a Board card, even while Hermes is closed.")
                }
                .disabled(!push.preferences.liveActivity)
                .accessibilityIdentifier("notifications.boardWork")
            } header: {
                Text("Lock Screen")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Self.lockScreen.footer)
                    if push.preferences.liveActivity, !ActivityAuthorizationInfo().areActivitiesEnabled {
                        Text("Live Activities are off for Hermes in iOS Settings, so none show.")
                    } else if let error = push.activityError {
                        Text(error.text)
                            .contextMenu { Button("Copy Details") { Pasteboard.copy(error.detail.text) } }
                    }
                    if let settings = URL(string: UIApplication.openNotificationSettingsURLString) {
                        Link("Notification Settings", destination: settings)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.ink)
                    }
                }
            }
            .disabled(push.isDenied)
            #endif

            Section {
                Picker(Self.badgeTitle, selection: $push.badgeMode) {
                    Text("Unread Chats").tag(PushShared.BadgeMode.unreadChats)
                    Text("Needs You").tag(PushShared.BadgeMode.needsYou)
                }
            } footer: {
                Text("Unread Chats counts the chats with new messages, muted ones left out, and what Hermes is waiting on you for. Needs You counts only what Hermes is waiting on you for.")
            }

            if let unreadable = push.unreadable {
                // `docs/errors.md` §13.2: notices that showed only the relay's kind-only text.
                Section {
                    HeldProblemCard(problem: Problem.pushUndecryptable(unreadable), context: Problem.Context(place: .gateway)) { action in
                        if action.readsAgain { push.checkUnreadableAgain() }
                    }
                    .accessibilityIdentifier("notifications.unreadable")
                }
            }

            Section {
                ForEach(app.bots) { bot in
                    let state = push.gatewayStates[bot.id] ?? .unknown
                    if state.isOn {
                        // Push on always opens its detail (the test, Stop Notifications). A plugin
                        // too old for Board work adds Update… when the app has a newer one to
                        // install; it opens the plugin's review, as Set Up… does (§5).
                        NavigationLink {
                            GatewayPushDetail(bot: bot)
                                .settingsPage(back: String(localized: "Notifications"))
                        } label: {
                            GatewayPushRow(bot: bot, state: state, boardUpdate: offersBoardUpdate(bot.id) ? { updatingPlugin = SetupGateway(id: bot.id) } : nil) {}
                        }
                    } else {
                        GatewayPushRow(bot: bot, state: state) { setupGateway = SetupGateway(id: bot.id) }
                    }
                    if let problem = gatewayProblem(state, bot: bot) {
                        // What failed, why and the fix, under its gateway (`docs/errors.md` §13.1).
                        HeldProblemCard(problem: problem, context: Problem.Context(bot.baseURL, name: bot.name, device: VoiceSetup.deviceKind)) { action in
                            switch action {
                            case .update: updatingPlugin = SetupGateway(id: bot.id)
                            case let action where action.readsAgain: push.checkAgain(bot.id)
                            default: break
                            }
                        }
                        .accessibilityIdentifier("notifications.gatewayProblem")
                    }
                }
            } header: {
                Text("Gateways")
            } footer: {
                #if os(macOS)
                Text("Notifications are encrypted on the gateway; only your devices can read them. While Hermes is open, the Mac gets them over the live connection.")
                #else
                Text("Each gateway sends its own notifications through the Hermes app plugin. They are encrypted on the gateway; only this device can read them, and they reach Apple through our relay.")
                #endif
            }
        }
        .formStyle(.grouped)
        .sheet(item: $setupGateway) { target in
            PushSetupSheet(gatewayID: target.id)
        }
        .sheet(item: $updatingPlugin) { target in
            if let workspace = app.workspaces[target.id] {
                NavigationStack {
                    AppPluginSetupPage(workspace: workspace, plugin: .push)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { updatingPlugin = nil }
                            }
                        }
                }
                #if os(macOS)
                .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
                #endif
            }
        }
        .navigationTitle("Notifications")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await push.refreshAuthorization()
            for workspace in app.workspaces.values { await push.check(workspace) }
        }
        // A Check Again wait belongs to this page: leaving it puts the row back to Offline.
        .onDisappear { push.cancelChecksAgain() }
    }

    /// The problem a gateway's row carries in full: a failed check, or a relay that's down or
    /// unchecked while push is on.
    private func gatewayProblem(_ state: PushCenter.GatewayState, bot: BotConfiguration) -> Problem? {
        if case .failed(let problem) = state { return problem }
        return state.relayProblem(gateway: bot.name)
    }

    private var sampleGateway: String {
        app.bots.first?.name ?? "Home Server"
    }

    private var deniedCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bell.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Theme.warning, in: .rect(cornerRadius: 7))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Notifications are off")
                        .foregroundStyle(Theme.primaryText)
                    Text("Hermes can’t reach you when it needs an answer. Turn them on in \(Self.systemSettingsName).")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            Divider()
            Button("Open \(Self.systemSettingsName)") { push.openSystemSettings() }
                .foregroundStyle(Theme.ink)
        }
        .padding(.vertical, 4)
    }

    /// Whether a gateway with push on has a plugin too old for Board work while this device wants
    /// it, and the app has the update to offer.
    private func offersBoardUpdate(_ id: UUID) -> Bool {
        #if os(iOS)
        push.preferences.liveActivity && push.preferences.boardWork && push.offersBoardWorkUpdate(id)
        #else
        false
        #endif
    }

    #if os(iOS)
    /// The Lock Screen section's words for this device: iPad or iPhone, and how it unlocks.
    private static let lockScreen: LockScreenWording = {
        let context = LAContext()
        // biometryType names the hardware even when no face or finger is enrolled, so it counts
        // only when biometrics can actually unlock this device.
        let canUseBiometrics = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        let unlock: LockScreenWording.Unlock = switch canUseBiometrics ? context.biometryType : LABiometryType.none {
        case .faceID: .faceID
        case .touchID: .touchID
        default: .passcode
        }
        return LockScreenWording(device: UIDevice.current.userInterfaceIdiom == .pad ? .iPad : .iPhone, unlock: unlock)
    }()
    #endif

    static var systemSettingsName: String {
        #if os(macOS)
        String(localized: "System Settings")
        #else
        String(localized: "iOS Settings")
        #endif
    }
}

/// One gateway's push status: on, not set up or stopped (Set Up…), or why not.
struct GatewayPushRow: View {
    let bot: BotConfiguration
    let state: PushCenter.GatewayState
    /// Push is on, but the plugin is too old for Board work: the row offers Update….
    var boardUpdate: (() -> Void)?
    let setUp: () -> Void
    @State private var editingSignIn = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if wraps {
                // Largest text: the row wraps, so the capsule sits under the words at the
                // leading edge rather than squeezing them (`docs/notifications.md` §5).
                VStack(alignment: .leading, spacing: 8) {
                    #if os(iOS)
                    BotAvatar(bot: bot, size: 34)
                    #endif
                    texts
                    trailing
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 12) {
                    #if os(iOS)
                    BotAvatar(bot: bot, size: 34)
                    #endif
                    texts
                    Spacer(minLength: 8)
                    trailing
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Only the phone and iPad form wraps; the Mac pane keeps its buttons trailing at every size.
    private var wraps: Bool {
        #if os(iOS)
        typeSize.isAccessibilitySize && hasCapsule
        #else
        false
        #endif
    }

    /// Whether the trailing place holds a button (or its kept place) rather than a dot or a spinner.
    private var hasCapsule: Bool {
        switch state {
        case .on: boardUpdate != nil
        case .unknown, .failed: false
        case .checking: PushCenter.shared.checkingAgain.contains(bot.id)
        default: true
        }
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(bot.name)
                .foregroundStyle(Theme.primaryText)
            if let detail {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .contextMenu {
                        // Apple's domain and code when it gave no push address (§13.1).
                        if case .notRegistered = state, let error = PushCenter.shared.tokenError {
                            Button("Copy Details") { Pasteboard.copy(error.detail.text) }
                        }
                    }
            }
        }
    }

    @ViewBuilder private var trailing: some View {
        switch state {
        case .on where boardUpdate != nil:
            Button("Update…") { boardUpdate?() }
                #if os(macOS)
                .buttonStyle(.bordered)
                #else
                .cardButton()
                #endif
        case .on(relay: .ok):
            #if os(macOS)
            Text("Push on").foregroundStyle(Theme.secondaryText)
            #else
            StatusDot(color: Theme.success)
            #endif
        case .on:
            // Push is on, but the relay is down or unchecked: the card below says which.
            StatusDot(color: Theme.warning)
        case .notInstalled, .needsBackend, .stopped:
            Button("Set Up…", action: setUp)
                #if os(macOS)
                .buttonStyle(.bordered)
                #else
                .cardButton()
                #endif
        case .needsSignIn:
            // Bot Mode's own fix, as its Setup row offers (`BotModeLinkButton`): never Check Again,
            // which would leave the refused sign-in where it is (`docs/notifications.md` §5).
            Button("Edit Sign-In…") { editingSignIn = true }
                #if os(macOS)
                .buttonStyle(.bordered)
                #else
                .cardButton()
                #endif
                .sheet(isPresented: $editingSignIn) {
                    NavigationStack {
                        BotEditorView(mode: .edit(bot)) { editingSignIn = false }
                    }
                    #if os(macOS)
                    .frame(width: 520).frame(minHeight: 420, idealHeight: 540)
                    #endif
                }
        case .checking where PushCenter.shared.checkingAgain.contains(bot.id):
            // The person's own wait: the spinner takes the button's place, so the row keeps its
            // size, and stands at the edge the button is aligned to.
            checkAgainButton
                .hidden()
                .overlay(alignment: wraps ? .leading : .trailing) { Spinner() }
        case .checking, .unknown:
            ProgressView().controlSize(.small)
        case .offline, .notRegistered:
            // Never a dead end (`docs/setup.md` §4.13).
            checkAgainButton
        case .failed:
            // The card under the row carries Check Again with the cause and the fix (§13.1).
            EmptyView()
        }
    }

    private var checkAgainButton: some View {
        Button("Check Again") { PushCenter.shared.checkAgain(bot.id) }
            #if os(macOS)
            .buttonStyle(.bordered)
            #else
            .cardButton()
            #endif
    }

    private var detail: String? {
        switch state {
        case .on where boardUpdate != nil:
            String(localized: "Push on. Board work needs a plugin update.")
        case .on(relay: let relay) where relay != .ok:
            // The card under the row names the relay's problem; the row only says push is on.
            String(localized: "Push on")
        case .on:
            #if os(macOS)
            nil
            #else
            String(localized: "Push on")
            #endif
        case .notInstalled:
            #if os(macOS)
            // The Mac notifies while it runs, plugin or not; the plugin is for iPhone and iPad.
            String(localized: "Notifies this Mac while Hermes is open. The Hermes app plugin also reaches your iPhone and iPad.")
            #else
            String(localized: "Needs the Hermes app plugin to send notifications.")
            #endif
        case .needsBackend:
            String(localized: "Needs Bot Mode, so Hermes can reach the plugin.")
        case .needsSignIn:
            String(localized: "Needs Bot Mode, which needs you to sign in again.")
        case .stopped:
            String(localized: "You stopped notifications from this gateway.")
        case .notRegistered(let reason):
            reason
        case .offline:
            String(localized: "Offline")
        case .failed:
            // The card under the row says what failed, why and how to fix it (§13.1).
            nil
        case .checking, .unknown:
            String(localized: "Checking…")
        }
    }
}

/// One gateway with push on: its status, a test notification, and turning it off for this device.
struct GatewayPushDetail: View {
    let bot: BotConfiguration
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var testing: TestState = .idle
    @State private var confirmingOff = false

    enum TestState: Equatable {
        case idle, sending, sent, failed(String), needsBotMode
    }

    private var push: PushCenter { .shared }

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: status)
                if let installation = push.installationID(for: bot.id) {
                    LabeledContent("Gateway ID", value: installation)
                        .textSelection(.enabled)
                }
            } footer: {
                Text("Notices from \(bot.name) are encrypted on the gateway for this device, then passed through our relay to Apple.")
            }
            if let problem = push.gatewayStates[bot.id]?.relayProblem(gateway: bot.name) {
                Section {
                    HeldProblemCard(problem: problem, context: Problem.Context(bot.baseURL, name: bot.name, device: VoiceSetup.deviceKind)) { action in
                        if action.readsAgain { push.checkAgain(bot.id) }
                    }
                }
            }
            Section {
                Button {
                    sendTest()
                } label: {
                    HStack {
                        Text("Send a Test Notification")
                        Spacer()
                        switch testing {
                        case .sending: ProgressView().controlSize(.small)
                        case .sent: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.success)
                        case .failed, .needsBotMode: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                        case .idle: EmptyView()
                        }
                    }
                }
                .disabled(testing == .sending)
                if case .failed(let message) = testing {
                    Text(message).font(.footnote).foregroundStyle(Theme.secondaryText)
                } else if testing == .needsBotMode, let workspace = app.workspaces[bot.id] {
                    // The test goes through the plugin, which Hermes reaches over Bot Mode (§13.1).
                    Text("The test didn't go out: it goes through Bot Mode, which isn't linked for \(bot.name).")
                        .font(.footnote).foregroundStyle(Theme.secondaryText)
                    BotModeLinkButton(workspace: workspace)
                }
            }
            Section {
                Button("Stop Notifications from \(bot.name)", role: .destructive) { confirmingOff = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(bot.name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog("Stop notifications from \(bot.name)?", isPresented: $confirmingOff, titleVisibility: .visible) {
            Button("Stop Notifications", role: .destructive) {
                if let workspace = app.workspaces[bot.id] { push.stopNotifications(from: workspace) }
                dismiss()
            }
        } message: {
            Text("This device leaves the gateway's list. Turn it back on with Set Up… here.")
        }
    }

    private var status: String {
        switch push.gatewayStates[bot.id] {
        case .on(relay: .ok): String(localized: "On")
        case .on(relay: let relay): String(localized: "On · \(Problem.pushRelay(relay, gateway: bot.name)?.headline ?? "")")
        default: String(localized: "Not set up")
        }
    }

    private func sendTest() {
        guard let workspace = app.workspaces[bot.id] else { return }
        guard let roster = workspace.roster else {
            testing = .needsBotMode
            return
        }
        testing = .sending
        let deviceID = push.shared.deviceID
        Task {
            do {
                try await AppPushClient { try await roster.request($0, $1) }.test(deviceID: deviceID)
                testing = .sent
            } catch {
                testing = .failed(Problem.pushTestFailed(error, in: workspace.problemContext(for: error)))
            }
        }
    }
}

/// The Settings row (`settings` → Notifications): "Approvals, replies, tasks · 2 of 3 gateways".
struct NotificationsSettingsRow: View {
    @Environment(AppModel.self) private var app
    private let push = PushCenter.shared

    var body: some View {
        NavigationLink {
            NotificationSettingsView()
        } label: {
            SettingsRowLabel(symbol: "bell", title: "Notifications", summary: summary)
        }
    }

    private var summary: String {
        if push.isDenied { return String(localized: "Off in \(NotificationSettingsView.systemSettingsName)") }
        let prefs = push.preferences
        var kinds: [String] = []
        if prefs.approvals { kinds.append(String(localized: "Approvals")) }
        if prefs.replies { kinds.append(kinds.isEmpty ? String(localized: "Replies") : String(localized: "replies")) }
        if prefs.tasks != .off { kinds.append(kinds.isEmpty ? String(localized: "Tasks") : String(localized: "tasks")) }
        let what = kinds.isEmpty ? String(localized: "Nothing") : kinds.joined(separator: ", ")
        return String(localized: "\(what) · \(push.enabledGatewayCount) of \(app.bots.count) gateways")
    }
}
