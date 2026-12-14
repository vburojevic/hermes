import HermesKit
import SwiftUI

// A chat's problems through the shared error views (`docs/errors.md` §8, `docs/chat.md` §2, §4d):
// a reply Hermes couldn't finish under its turn, a message Hermes didn't take above the
// composer, an error banner above the composer, and a chat that wouldn't load.

extension ConversationModel {
    /// A presenter for one of this chat's problems. Check Again walks the connection to the place
    /// the problem is about, Bot Mode's backend or the gateway (`docs/errors.md` §3.1).
    func presenter(for problem: Problem, onAction: @escaping (Problem.Action) -> Void) -> ProblemPresenter {
        let place: Problem.Context.Place = problem.family == .botMode || problem.family == .access ? .backend : .gateway
        let check = problem.checksAgain ? connectionCheck(place) : nil
        return ProblemPresenter(
            problem: problem, url: check?.url, context: problemContext(place), environment: check?.environment,
            onAction: onAction)
    }

    /// The actions every place in a chat answers the same way. False for one the caller handles.
    func perform(_ action: Problem.Action, router: WindowRouter?) -> Bool {
        switch action {
        case .reload, .checkAgain: reload()
        case .stopAgain: stop()
        case .sendAgain: retryLastMessage()
        case .newChatWithMessage: moveDraftToNewChat()
        // The gateway's editor holds its address, key, sign-in, access and certificate.
        case .setUpBotMode, .editGateway, .editBackend, .editSignIn, .signIn, .access, .importCertificate,
             .replaceCertificate:
            guard let bot = workspace?.bot else { return true }
            router?.sheet = .editGateway(bot)
        case .scanCode:
            #if os(iOS)
            router?.sheet = .scanner
            #else
            // The Mac has no camera scanner: the key goes in the gateway's editor.
            guard let bot = workspace?.bot else { return true }
            router?.sheet = .editGateway(bot)
            #endif
        default: return false
        }
        return true
    }
}

/// The reply Hermes couldn't finish, under its turn (`runFailedRow`, `docs/chat.md` §2): Hermes's
/// reason once, the one action that can help, Details for the rest, and Dismiss. A provider that
/// can't answer offers its fix here: a key, a sign-in or a provider, through Bot Mode.
struct ChatFailureRow: View {
    let failure: TurnFailure
    let conversation: ConversationModel

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var presenter: ProblemPresenter?
    @State private var details = false
    @State private var addingKey = false
    @State private var choosingProvider = false
    /// What the row says once the provider's fix worked.
    @State private var fixed: Problem?
    @State private var signingIn = false
    @State private var signInFailed = false

    private var problem: Problem {
        var problem = fixed ?? failure.provider.map { provider in
            let canFix = conversation.canSaveProviderKey && !signInFailed
                && (provider.kind != .notConfigured || conversation.workspace != nil)
            return Problem.provider(provider, gateway: conversation.gatewayName, canFix: canFix)
        } ?? failure.problem
        if failure.mayResend { problem = problem.offeringSendAgain }
        return problem
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let presenter {
                ProblemRow(presenter: presenter, onDetails: Self.hasDetails(problem, presenter) ? { details = true } : nil,
                           startFresh: startFresh)
                    .overlay(alignment: .topTrailing) { DismissProblem(action: conversation.dismissTurnError) }
            }
            if signingIn {
                HStack(spacing: 8) {
                    Spinner()
                    Text("Waiting for the sign-in in the browser…")
                }
                .font(.footnote)
                .foregroundStyle(Theme.secondaryText)
                .padding(.horizontal, 14)
            }
        }
        .onChange(of: problem, initial: true) { _, problem in
            presenter?.stop()
            presenter = conversation.presenter(for: problem) { handle($0) }
        }
        .sheet(isPresented: $details) {
            if let presenter { ProblemDetailsSheet(presenter: presenter) }
        }
        .sheet(isPresented: $addingKey) {
            if let provider = failure.provider {
                ProviderKeySheet(problem: provider, gatewayName: conversation.gatewayName) { key in
                    try await conversation.saveProviderKey(key, for: provider)
                    fixed = .providerFixed(gateway: conversation.gatewayName, signedIn: false)
                }
            }
        }
        .sheet(isPresented: $choosingProvider) {
            if let workspace = conversation.workspace {
                SetupFlowView(workspace: workspace, startAt: .model, modelOnly: true) { choosingProvider = false }
                    #if os(macOS)
                    .frame(width: 560, height: 680)
                    #endif
            }
        }
    }

    /// A Bot Chat whose reply fails the same way every time offers Archive and Start Fresh
    /// (`startFreshFailedRow`, `docs/bots-groups-skills.md` §1.5).
    private var startFresh: StartFreshOffer? {
        guard fixed == nil, conversation.startsFresh(after: failure),
              let roster = conversation.roster, let name = conversation.botName else { return nil }
        return StartFreshOffer(
            botTitle: conversation.botTitle(name) ?? name,
            isBusy: conversation.isWorking || roster.isStartingFresh(name)
        ) { roster.startFresh[name] = .confirming }
    }

    /// Details opens the card when there's more than the row shows: steps, what Hermes checked,
    /// the error's code, or another action.
    static func hasDetails(_ problem: Problem, _ presenter: ProblemPresenter) -> Bool {
        !problem.fix.isEmpty || problem.detail != nil || !problem.buttons.secondary.isEmpty || !presenter.rows.isEmpty
    }

    private func handle(_ action: Problem.Action) {
        details = false
        switch action {
        case .tryAgain, .retry: conversation.retryLastMessage()
        case .addKey: addingKey = true
        case .chooseProvider: choosingProvider = true
        case .signIn: if let provider = failure.provider { signIn(provider) }
        default: _ = conversation.perform(action, router: router)
        }
    }

    private func signIn(_ provider: ProviderProblem) {
        guard !signingIn else { return }
        signingIn = true
        Task {
            defer { signingIn = false }
            do {
                if try await conversation.signInToProvider(provider) {
                    fixed = .providerFixed(gateway: conversation.gatewayName, signedIn: true)
                } else {
                    // The row falls back to the steps to run on the gateway's computer.
                    signInFailed = true
                }
            } catch {
                signInFailed = true
                conversation.banner = conversation.problem(error, .backend)
            }
        }
    }
}

/// A message Hermes didn't take, above the composer (`refusalRow`, `docs/chat.md` §4d): Hermes's
/// words, never red, Try Again only where sending again can help, and Dismiss.
struct ChatRefusalNotice: View {
    let notice: RefusedNotice
    let conversation: ConversationModel

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var presenter: ProblemPresenter?

    var body: some View {
        // A stack, not a Group: a Group hands its modifiers to its children, so with none yet the
        // presenter below would never be made.
        ZStack {
            if let presenter {
                // Its own height: the row's quote bar takes all the height it's offered, and above
                // the composer that's the whole chat.
                ProblemRow(presenter: presenter)
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .topTrailing) { DismissProblem { conversation.refusedNotice = nil } }
                    .glassEffect(.regular, in: .rect(cornerRadius: Theme.Radius.card))
            }
        }
        .onChange(of: notice.problem, initial: true) { _, problem in
            presenter?.stop()
            presenter = conversation.presenter(for: problem) { action in
                switch action {
                case .tryAgain, .retry: conversation.retryRefused()
                default: _ = conversation.perform(action, router: router)
                }
            }
        }
    }
}

/// An error above the composer (`ProblemBanner`, `docs/errors.md` §8.1): what happened and what to
/// do, Details for the card, and Dismiss.
struct ChatProblemBanner: View {
    let problem: Problem
    let conversation: ConversationModel

    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var presenter: ProblemPresenter?
    @State private var details = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if let presenter {
                ProblemBanner(presenter: presenter) { details = true }
                Button { conversation.banner = nil } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 44, height: 44)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .accessibilityLabel("Dismiss")
            }
        }
        .onChange(of: problem, initial: true) { _, problem in
            presenter?.stop()
            presenter = conversation.presenter(for: problem) { handle($0) }
            presenter?.onRecovered = { conversation.banner = nil }
        }
        .sheet(isPresented: $details) {
            if let presenter { ProblemDetailsSheet(presenter: presenter) }
        }
    }

    private func handle(_ action: Problem.Action) {
        details = false
        switch action {
        case .tryAgain, .retry:
            // An answer, a setting or a command that didn't go goes again (`docs/errors.md` §8.4).
            // Otherwise the message is back in the field and goes again, or the chat loads again.
            if conversation.retryBanner() { return }
            if conversation.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                conversation.reload()
            } else {
                conversation.send()
            }
        case .update: openSetup()
        default: _ = conversation.perform(action, router: router)
        }
    }

    /// Updating Hermes is in Settings → Setup.
    private func openSetup() {
        #if os(macOS)
        UserDefaults.standard.set("setup", forKey: MacSettingsView.paneKey)
        openSettings()
        #else
        router?.sheet = .settings
        #endif
    }
}

/// A command that didn't run, under its card (`docs/errors.md` §8.6): what went wrong, or
/// Hermes's own words when it refused, never empty, with Try Again or the fix.
struct ChatCommandProblem: View {
    let problem: Problem
    let entry: CommandEntry
    let conversation: ConversationModel

    @Environment(WindowRouter.self) private var router: WindowRouter?
    @State private var presenter: ProblemPresenter?

    var body: some View {
        // A stack, not a Group, so the presenter below is made before there's anything to show.
        ZStack {
            if let presenter {
                ProblemCard(presenter: presenter)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: problem, initial: true) { _, problem in
            presenter?.stop()
            presenter = conversation.presenter(for: problem) { action in
                switch action {
                case .tryAgain, .retry: conversation.retryCommand(entry)
                default: _ = conversation.perform(action, router: router)
                }
            }
        }
    }
}

/// A chat that wouldn't load and has nothing to show (`errorScreen`, `docs/errors.md` §8.1).
struct ChatLoadProblem: View {
    let problem: Problem
    let conversation: ConversationModel

    @Environment(WindowRouter.self) private var router: WindowRouter?
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @State private var presenter: ProblemPresenter?

    var body: some View {
        // A stack, not a Group, so the presenter below is made before there's anything to show.
        ZStack {
            if let presenter {
                ScrollView {
                    ProblemCard(presenter: presenter, size: .screen)
                        .padding(20)
                        .frame(maxWidth: 560)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .onChange(of: problem, initial: true) { _, problem in
            presenter?.stop()
            presenter = conversation.presenter(for: problem) { action in
                switch action {
                case .tryAgain, .retry: conversation.reload()
                case .update:
                    // Updating Hermes is in Settings → Setup.
                    #if os(macOS)
                    UserDefaults.standard.set("setup", forKey: MacSettingsView.paneKey)
                    openSettings()
                    #else
                    router?.sheet = .settings
                    #endif
                default: _ = conversation.perform(action, router: router)
                }
            }
            presenter?.onRecovered = conversation.reload
        }
    }
}

/// The whole card for a problem a row or banner shows in short, in a sheet.
private struct ProblemDetailsSheet: View {
    let presenter: ProblemPresenter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                ProblemCard(presenter: presenter)
                    .padding(20)
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 360)
        #endif
        .presentationDetents([.medium, .large])
    }
}

/// Dismiss, in the corner of a row: 44 pt to hit, without making the row taller.
private struct DismissProblem: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.caption.weight(.bold))
                .foregroundStyle(Theme.secondaryText)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
        .padding(.trailing, 2)
        .accessibilityLabel("Dismiss")
    }
}

/// Archive and Start Fresh's two alerts (`startFreshAlert`, `startFreshErrorAlert`,
/// `docs/bots-groups-skills.md` §1.5): the ask before, and what went wrong with Try Again. Start
/// Fresh is the default and not destructive: the old chat stays on Hermes whole.
struct StartFreshAlerts: ViewModifier {
    let roster: BotRoster?
    let botName: String?
    let botTitle: String?

    private var step: BotRoster.StartFreshStep? {
        botName.flatMap { roster?.startFresh[$0] }
    }

    private var failure: String? {
        if case .failed(let message) = step { message } else { nil }
    }

    private var title: String { botTitle ?? botName ?? "" }

    func body(content: Content) -> some View {
        content
            .alert(
                String(localized: "Archive this chat and start fresh?"),
                isPresented: binding { $0 == .confirming }
            ) {
                Button(String(localized: "Cancel"), role: .cancel) {}
                Button(String(localized: "Start Fresh"), action: start)
                    .keyboardShortcut(.defaultAction)
            } message: {
                Text("This chat stays archived on Hermes with all its messages. \(title) keeps its memory, skills and settings, and a new chat opens.")
            }
            .alert(
                String(localized: "Couldn't archive the chat with \(title)"),
                isPresented: binding { if case .failed = $0 { true } else { false } },
                presenting: failure
            ) { _ in
                Button(String(localized: "OK"), role: .cancel) {}
                Button(String(localized: "Try Again"), action: start)
                    .keyboardShortcut(.defaultAction)
            } message: { message in
                Text(message)
            }
    }

    /// Shown while the step matches; closing it clears only that step, so a Try Again that's
    /// already archiving keeps its toast.
    private func binding(_ matches: @escaping (BotRoster.StartFreshStep) -> Bool) -> Binding<Bool> {
        Binding(
            get: { step.map(matches) ?? false },
            set: { shown in
                guard !shown, let roster, let botName, let step = roster.startFresh[botName], matches(step) else { return }
                roster.startFresh[botName] = nil
            }
        )
    }

    private func start() {
        guard let roster, let botName else { return }
        // Archiving from here on: closing the alert leaves it alone.
        roster.startFresh[botName] = nil
        Task { await roster.archiveAndStartFresh(botName) }
    }
}

/// The archive on its way, under the toolbar (`startFreshToast`): the app's own waiting, so a
/// spinner, on one capsule of Liquid Glass. VoiceOver hears "Starting fresh".
struct StartFreshToast: View {
    var body: some View {
        HStack(spacing: 8) {
            Spinner()
            Text("Starting fresh…")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 40)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Starting fresh")
        .accessibilityIdentifier("startFreshToast")
        .task { AccessibilityNotification.Announcement(String(localized: "Starting fresh")).post() }
    }
}
