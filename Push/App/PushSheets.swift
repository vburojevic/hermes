import HermesKit
import HermesPush
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Asking in context (`permissionPrime`): after the first approval, a turn over 30 s, or leaving
/// while one runs (then on the way back), never at launch. Shows what a notification will look
/// like before the system asks.
struct PermissionPrimeSheet: View {
    let reason: PushCenter.PrimeReason
    @Environment(\.dismiss) private var dismiss
    @State private var asking = false
    /// Why notifications aren't on after asking: a no at the system's question, or a question
    /// that never showed. The sheet stays on it rather than closing without a word
    /// (`docs/errors.md` §12 perm.notificationsPrime).
    @State private var problem: Problem?

    var body: some View {
        VStack(spacing: 20) {
            SampleNotification()
            VStack(spacing: 8) {
                Text(problem?.headline ?? String(localized: "Know when Hermes needs you"))
                    .font(.title2.bold())
                    .foregroundStyle(Theme.primaryText)
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("notifications.prime.message")
            if problem == nil {
                VStack(alignment: .leading, spacing: 14) {
                    ReasonRow(symbol: "hand.raised", title: "Approvals and questions", detail: "Answer from the Lock Screen, even mid-task.")
                    ReasonRow(symbol: "bubble.left.and.text.bubble.right", title: "Replies while you’re away", detail: "When a long answer finishes.")
                    ReasonRow(symbol: "calendar.badge.clock", title: "Tasks and Bots", detail: "Scheduled results, and Bots that mention you.")
                }
                .padding(.horizontal, 6)
            }
            VStack(spacing: 6) {
                Button {
                    if problem?.actions.contains(.tryAgain) == false {
                        PushCenter.shared.openSystemSettings()
                    } else {
                        ask()
                    }
                } label: {
                    ZStack {
                        Text(primaryTitle)
                            .font(.body.weight(.semibold))
                            .opacity(asking ? 0 : 1)
                        if asking { ProgressView().tint(Theme.inkForeground) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 50)
                }
                .inkFilledButton()
                .accessibilityIdentifier("notifications.prime.primary")
                if problem?.actions.contains(.copyDetails) == true, let detail = problem?.detail {
                    Button("Copy Details") { Pasteboard.copy(detail.text) }
                        .font(.body)
                        .foregroundStyle(Theme.ink)
                        .frame(minHeight: 44)
                        .buttonStyle(.plain)
                }
                Button(problem == nil ? "Not Now" : "Done") {
                    // Not Now holds the next ask for a week; after an answer there's nothing to hold.
                    if problem == nil { PushCenter.shared.notNow() }
                    dismiss()
                }
                .font(.body)
                .foregroundStyle(Theme.secondaryText)
                .frame(minHeight: 44)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 16)
        #if os(iOS)
        .presentationDetents([.height(640), .large])
        .presentationCornerRadius(46)
        #else
        .frame(width: 420)
        #endif
        .interactiveDismissDisabled(asking)
        .onChange(of: PushCenter.shared.authorization) { _, now in
            // Turned on in Settings while the sheet waited: nothing is left to say.
            if problem != nil, now == .authorized || now == .provisional { dismiss() }
        }
    }

    private var subtitle: String {
        guard let problem else {
            return String(localized: "Hermes keeps working after you leave the app. Notifications bring you back when it matters.")
        }
        return ([problem.cause].compactMap { $0 } + problem.fix).joined(separator: " ")
    }

    private var primaryTitle: String {
        guard let problem else { return String(localized: "Turn On Notifications") }
        return problem.actions.contains(.tryAgain)
            ? String(localized: "Try Again")
            : String(localized: "Open \(NotificationSettingsView.systemSettingsName)")
    }

    private func ask() {
        guard !asking else { return }
        asking = true
        Task {
            let outcome = await PushCenter.shared.requestAuthorization()
            asking = false
            if let outcome { problem = outcome } else { dismiss() }
        }
    }
}

/// The notification the sheet shows as an example (`notificationApproval`).
private struct SampleNotification: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.black)
                .frame(width: 38, height: 38)
                .overlay { HermesMark().fill(.white).padding(9) }
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Label("TIME SENSITIVE", systemImage: "clock")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Theme.secondaryText)
                HStack(alignment: .firstTextBaseline) {
                    Text("Hermes needs your OK").font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("now").font(.caption).foregroundStyle(Theme.secondaryText)
                }
                Text("Disk cleanup on the NAS").font(.subheadline.weight(.semibold))
                Text("Run rm -rf ~/snapshots/2026-0[1-8]-* on Home Server?")
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.primaryText)
        }
        .padding(14)
        .background(Theme.surfaceRaised, in: .rect(cornerRadius: 24, style: .continuous))
        .shadow(color: Theme.shadow, radius: 12, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Example: Hermes needs your OK. Disk cleanup on the NAS. Run a command on Home Server?")
    }
}

private struct ReasonRow: View {
    let symbol: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .frame(width: 30)
                .foregroundStyle(Theme.primaryText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(Theme.primaryText)
                Text(detail).font(.subheadline).foregroundStyle(Theme.secondaryText)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Set Up Push (`pushSetup`): push's review (`pluginReviewPush`, `docs/plugins.md` §2.1): what
/// it can do, the promise, the source, Install on <gateway> (Hermes and every Bot), and Set Up in
/// Terminal Instead. Without Bot Mode, the way to link it and the commands. The sheet polls the
/// gateway and closes with a check mark once the plugin answers, however it got there.
struct PushSetupSheet: View {
    let gatewayID: UUID
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var isDone = false
    @State private var flow = PushSetupFlow()
    /// Why push isn't on yet, kept as it was when the sheet stopped waiting, so a later check
    /// doesn't swap it out from under the person.
    @State private var stopped: Problem?
    /// Each Check Again starts a new poll, and another minute.
    @State private var round = 0

    /// Where people get the plugin.
    static let pluginSource = "vburojevic/hermes-app-push"
    static let installCommand = "hermes plugins install \(pluginSource) --enable"
    /// Each Bot is a profile with its own plugins.
    static let profilesCommand = "for p in $(ls ~/.hermes/profiles 2>/dev/null); do hermes -p \"$p\" plugins install \(pluginSource) --enable; done"
    static let restartCommand = "hermes gateway restart"
    static let allCommands = [installCommand, profilesCommand, restartCommand].joined(separator: "\n")

    private var bot: BotConfiguration? { app.bots.first { $0.id == gatewayID } }
    private var state: PushCenter.GatewayState { PushCenter.shared.gatewayStates[gatewayID] ?? .unknown }

    var body: some View {
        NavigationStack {
            Group {
                switch flow.page(state.setupCheck, hasRoster: app.workspaces[gatewayID]?.roster != nil, isDone: isDone) {
                case .done:
                    done
                case .needsBotMode:
                    ScrollView {
                        VStack(spacing: 20) {
                            needsBackend
                            steps
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 24)
                    }
                    .navigationTitle("Set Up Push")
                case .review:
                    if let workspace = app.workspaces[gatewayID] {
                        AppPluginReviewView(workspace: workspace, plugin: .push, offersTerminal: true)
                    }
                case .waiting:
                    // pushSetupWaiting: until a check says the plugin is missing, nothing offers
                    // an install.
                    Spinner()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .navigationTitle("Set Up Push")
                case .problem:
                    problem
                        .navigationTitle("Set Up Push")
                }
            }
            .onChange(of: state, initial: true) { _, state in
                flow.saw(state.setupCheck)
                // Offline, not registered or failed: the sheet stays and says why, with Check
                // Again (`docs/errors.md` §13.1 push.sheetClosed).
                if stopped == nil, flow.page(state.setupCheck, hasRoster: hasRoster, isDone: isDone) == .problem {
                    stopped = problem(for: state)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .task(id: round) { await poll() }
        #if os(macOS)
        .frame(width: 520, height: 640)
        #else
        .presentationDetents([.large])
        #endif
    }

    private var done: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.success).frame(width: 68, height: 68)
                Image(systemName: "checkmark").font(.title.bold()).foregroundStyle(.white)
            }
            Text("Push is on for \(bot?.name ?? "")")
                .font(.title2.bold())
                .foregroundStyle(Theme.primaryText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var hasRoster: Bool { app.workspaces[gatewayID]?.roster != nil }

    private var gatewayName: String { bot?.name ?? String(localized: "The gateway") }

    /// pushSetup's stop: why push isn't on yet and Check Again, never a sheet that closes on its
    /// own or a spinner that never ends.
    @ViewBuilder private var problem: some View {
        if let stopped, let bot {
            ScrollView {
                HeldProblemCard(
                    problem: stopped, context: Problem.Context(bot.baseURL, name: bot.name, device: VoiceSetup.deviceKind),
                    size: .screen
                ) { action in
                    if action.readsAgain { checkAgain() }
                }
                .padding(20)
            }
            .accessibilityIdentifier("pushSetup.problem")
        }
    }

    /// What the stop says: the check's own problem, or the state it ended in.
    private func problem(for state: PushCenter.GatewayState) -> Problem {
        switch state {
        case .failed(let problem):
            problem
        case .notRegistered(let reason):
            Problem.pushSetupEnded(reason, gateway: gatewayName)
        case .offline:
            Problem.pushSetupEnded(String(localized: "\(gatewayName) isn't answering."), gateway: gatewayName)
        default:
            Problem.pushSetupNoAnswer(gateway: gatewayName)
        }
    }

    private func checkAgain() {
        stopped = nil
        flow.checkAgain()
        round += 1
    }

    /// The commands, for a gateway the app can't install on (no Bot Mode).
    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            step(1, "Install it in Hermes and every Bot", command: Self.installCommand + "\n" + Self.profilesCommand)
            Divider().padding(.leading, 16)
            step(2, "Restart the gateway", command: Self.restartCommand)
        }
        .background(Theme.groupedCell, in: .rect(cornerRadius: 24))
    }

    private func step(_ number: Int, _ title: LocalizedStringKey, command: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("\(number)")
                    .font(.footnote.bold())
                    .foregroundStyle(Theme.inkForeground)
                    .frame(width: 22, height: 22)
                    .background(Theme.ink, in: .circle)
                    .accessibilityHidden(true)
                Text(title)
                    .foregroundStyle(Theme.primaryText)
            }
            SetupCommand(command: command)
        }
        .padding(16)
    }

    private var needsBackend: some View {
        VStack(spacing: 12) {
            Text("The app reaches the plugin through the gateway’s Hermes backend (`hermes serve`). Link Bot Mode for \(bot?.name ?? "this gateway") first, then set up push.")
                .font(.subheadline)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
            // The way there, not just the sentence (`docs/setup.md` §4.1); the sheet goes on
            // once Bot Mode answers.
            if let workspace = app.workspaces[gatewayID] {
                BotModeLinkButton(workspace: workspace)
            }
            SetupDocsLink(url: GatewaySetup.Docs.botMode)
                .font(.footnote)
        }
        .padding(16)
        .background(Theme.groupedCell, in: .rect(cornerRadius: 24))
    }

    /// Asks the gateway every few seconds; closes with a check mark when the plugin answers. A
    /// gateway this device stopped takes it back first. It stops when the check ends without
    /// push, and gives up waiting after a minute (`docs/errors.md` §13.1 push.sheetClosed).
    private func poll() async {
        #if DEBUG
        if PushCenter.debugStates.contains("noAnswer") {
            flow.giveUp(state.setupCheck, hasRoster: hasRoster)
            if flow.gaveUp { stopped = Problem.pushSetupNoAnswer(gateway: gatewayName) }
            return
        }
        #endif
        PushCenter.shared.resumeNotifications(gatewayID)
        let started = ContinuousClock.now
        while !Task.isCancelled {
            await PushCenter.shared.recheck(gatewayID)
            if state.isOn {
                isDone = true
                try? await Task.sleep(for: .seconds(1.6))
                dismiss()
                return
            }
            if stopped != nil { return }
            if ContinuousClock.now - started >= PushSetupFlow.giveUpAfter {
                flow.giveUp(state.setupCheck, hasRoster: hasRoster)
                if flow.gaveUp {
                    stopped = Problem.pushSetupNoAnswer(gateway: gatewayName)
                    return
                }
            }
            // Cancelled when the sheet closes or Check Again starts a new poll.
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

private extension PushCenter.GatewayState {
    /// What the Set Up Push sheet needs from a check (`PushSetupFlow`).
    var setupCheck: PushSetupFlow.Check {
        switch self {
        case .notInstalled: .missing
        case .needsBackend, .needsSignIn: .needsBotMode
        case .offline, .notRegistered, .failed: .ended
        default: .other
        }
    }
}
