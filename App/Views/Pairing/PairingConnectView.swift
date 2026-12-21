import HermesKit
import SwiftUI

/// Connects to a gateway from a pairing code or `hermesapp://connect` link: confirms first for
/// links from elsewhere, goes straight ahead for codes scanned in Hermes.
struct PairingConnectView: View {
    let link: PairingLink
    var connectsRightAway = false
    /// Whether this view sets its sheet's height (a link opened from elsewhere): half height to ask,
    /// full height once something goes wrong, so the cause and its fix aren't below the fold.
    var sizesSheet = false

    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.pausesDecorativeMotion) private var motionPaused
    @State private var password = ""
    @State private var phase = Phase.idle
    @State private var isUpdate = false
    @State private var connectTask: Task<Void, Never>?
    @State private var celebrations = 0
    /// The Access settings pairing checks with, set up after an access gateway turned it away
    /// (`pairingAccess`, `docs/connecting-and-voice.md` §11.5).
    @State private var access: GatewayAccessDraft?
    @State private var accessCheck: AccessCheck?
    @State private var showsAccess = false
    /// Whether a VPN is up, so a Tailscale name that can't be found says MagicDNS isn't answering.
    @State private var route: RouteWatcher?
    @FocusState private var focusesPassword: Bool
    #if os(iOS)
    @State private var detent = PresentationDetent.medium
    #endif

    private enum Phase: Equatable {
        case idle
        case connecting(AppModel.PairingStep)
        case connected
        /// The cause's own row (`docs/errors.md` §6 `pair.botMode`, `pair.genericCatch`).
        case failed(Problem, botModeFailed: Bool)
        /// An access gateway answered, not Hermes: pairing waits for its Access settings.
        case accessRefused(AccessRefusal)
    }

    private var needsPassword: Bool { link.backend?.signIn == .password }
    private var isBusy: Bool { if case .connecting = phase { true } else { false } }
    private var allowsCelebrationMotion: Bool {
        !reduceMotion && !motionPaused && !PowerState.shared.isLowPower
    }

    /// `mac.tail0.ts.net:8642`
    /// The whole address, scheme included: whoever made the link chose the name, not this.
    private var address: String {
        var text = link.gateway.host() ?? link.gateway.absoluteString
        if let port = link.gateway.port { text += ":\(port)" }
        return (link.gateway.scheme.map { "\($0)://" } ?? "") + text
    }

    /// Plain http to an address on the internet: the key and every chat travel readable.
    private var isInsecureOverInternet: Bool { Self.isInsecureOverInternet(link) }

    static func isInsecureOverInternet(_ link: PairingLink) -> Bool {
        link.gateway.scheme?.lowercased() == "http" && !BotConfiguration.looksLocal(link.gateway.host() ?? "")
    }

    /// A saved gateway goes by this name at another address: the link may be passing for it.
    private var namesAnotherGateway: BotConfiguration? {
        guard !isUpdate else { return nil }
        return app.bots.first { $0.name.localizedCaseInsensitiveCompare(link.name) == .orderedSame && $0.baseURL != link.gateway }
    }

    init(link: PairingLink, connectsRightAway: Bool = false, sizesSheet: Bool = false) {
        self.link = link
        self.connectsRightAway = connectsRightAway
        self.sizesSheet = sizesSheet
        // A code scanned in Hermes opens already connecting, so the title doesn't flash a question.
        let startsConnecting = connectsRightAway && link.backend?.signIn != .password && !Self.isInsecureOverInternet(link)
        _phase = State(initialValue: startsConnecting ? .connecting(.gateway) : .idle)
    }

    var body: some View {
        // Centred when it fits; scrolls at large text sizes and in landscape.
        ViewThatFits(in: .vertical) {
            details
            ScrollView { details }
                .scrollBounceBehavior(.basedOnSize)
        }
        .frame(maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            actions
        }
        .background(Theme.canvas)
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85), value: phase)
        .sensoryFeedback(.success, trigger: celebrations)
        .onAppear {
            isUpdate = app.existingBot(for: link) != nil
            if route == nil { route = RouteWatcher { _ in } }
            if needsPassword {
                focusesPassword = true
            } else if connectsRightAway {
                // A scanned code connects at once, unless there's a warning to read first.
                if isInsecureOverInternet || namesAnotherGateway != nil {
                    phase = .idle
                } else {
                    start(includingBotMode: true)
                }
            }
        }
        .onDisappear {
            connectTask?.cancel()
            route?.cancel()
            route = nil
        }
        .sheet(isPresented: $showsAccess) {
            accessSheet
        }
        #if os(iOS)
        .modifier(SheetHeight(isOn: sizesSheet, detent: $detent))
        #endif
        .onChange(of: phase) { _, new in
            switch new {
            case .failed(let problem, _):
                AccessibilityNotification.Announcement(problem.message).post()
                #if os(iOS)
                detent = .large
                #endif
            case .accessRefused(let refusal):
                AccessibilityNotification.Announcement(refusal.title).post()
                #if os(iOS)
                detent = .large
                #endif
            case .connected:
                AccessibilityNotification.Announcement(String(localized: "Connected")).post()
            default:
                break
            }
        }
    }

    private var details: some View {
            VStack(spacing: 0) {
                badge
                    .padding(.bottom, 24)
                Text(title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(Theme.primaryText)
                    .id(title)
                    .transition(.blurReplace)
                Text(address)
                    .font(.subheadline.monospaced())
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, 6)

                VStack(spacing: 10) {
                    if isInsecureOverInternet {
                        warning("This address isn't encrypted and isn't on your network: the API key and your chats would travel readable. Connect only if you trust every network in between.")
                    }
                    if let saved = namesAnotherGateway {
                        warning("You already have a gateway called \(saved.name) at another address. Connect only if you made this code yourself.")
                    }
                    fact("Chats, tasks and skills from this gateway", symbol: "bubble.left.and.bubble.right")
                    if link.backend != nil {
                        fact("Bot Mode: your Bots, their chats and routines", symbol: "face.smiling")
                    }
                    fact("The API key is saved in this device's Keychain", symbol: "key")
                }
                .padding(.top, 22)

                if needsPassword {
                    SecureField("Bot Mode password", text: $password, prompt: Text("Password for \(link.backend?.username ?? "admin")"))
                        .textContentType(.password)
                        .focused($focusesPassword)
                        .padding(12)
                        .background(Theme.surface, in: .rect(cornerRadius: 12, style: .continuous))
                        .padding(.top, 18)
                        .onSubmit(connect)
                        .disabled(isBusy)
                }

                if case .accessRefused(let refusal) = phase {
                    accessCard(refusal)
                        .padding(.top, 18)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }

                if case .failed(let problem, let botModeFailed) = phase {
                    ProblemHost(problem: problem, make: { presenter(for: $0, botModeFailed: botModeFailed) }) {
                        ProblemCard(presenter: $0)
                    }
                    .padding(.top, 18)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 36)
            .padding(.bottom, 12)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
    }

    private var title: String {
        switch phase {
        case .connected:
            String(localized: "Connected to \(link.name)")
        case .connecting:
            String(localized: "Connecting to \(link.name)…")
        case .accessRefused:
            String(localized: "Sign-in needed first")
        default:
            isUpdate ? String(localized: "Update \(link.name)?") : String(localized: "Connect to \(link.name)?")
        }
    }

    /// The wing, turning into a check (with a burst) once connected.
    private var badge: some View {
        ZStack {
            Circle()
                .fill(phase == .connected ? Theme.success.opacity(0.2) : BotAccent.gold.color.opacity(0.18))
                .frame(width: 92, height: 92)
            if phase == .connected {
                Image(systemName: "checkmark")
                    .font(.system(size: 38, weight: .bold))
                    .foregroundStyle(Theme.success)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            } else {
                HermesMarkView(isAnimating: isBusy, color: Theme.primaryText)
                    .frame(width: 46)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
            SparkleBurst(color: Theme.success, trigger: celebrations, radius: 60)
        }
        .scaleEffect(phase == .connected && !reduceMotion ? 1.06 : 1)
        .accessibilityHidden(true)
    }

    private var actions: some View {
        VStack(spacing: 12) {
            if case .failed(_, true) = phase {
                Button("Connect Without Bot Mode") { connect(includingBotMode: false) }
                    .glassButton()
                    .controlSize(.large)
            } else if case .failed = phase {
                Button("Edit Address") {
                    connectTask?.cancel()
                    if let router {
                        router.afterDismiss = { router.sheet = .addGateway }
                    }
                    dismiss()
                }
                .glassButton()
                .controlSize(.large)
                .accessibilityIdentifier("pairing.arrival.editAddress")
            }
            if case .accessRefused = phase {
                Button {
                    showsAccess = true
                } label: {
                    Text("Set Up Access…")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .keyboardShortcut(.defaultAction)
                .prominentGlassButton()
            } else {
                connectButton
            }

            Button("Cancel", role: .cancel) {
                connectTask?.cancel()
                dismiss()
            }
            .keyboardShortcut(.cancelAction)
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .disabled(phase == .connected)
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity)
        .background(Theme.canvas)
    }

    private var connectButton: some View {
            Button(action: { connect() }) {
                ZStack {
                    switch phase {
                    case .connecting(let step):
                        HStack(spacing: 10) {
                            Spinner()
                            Text(step == .gateway ? LocalizedStringKey("Checking the gateway…") : "Signing in to Bot Mode…")
                        }
                        .transition(.blurReplace)
                    case .connected:
                        Label("Connected", systemImage: "checkmark")
                            .transition(.blurReplace)
                    case .failed, .accessRefused:
                        Text("Try Again")
                            .transition(.blurReplace)
                    case .idle:
                        Text(isUpdate ? "Update" : "Connect")
                            .transition(.blurReplace)
                    }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 30)
            }
            .keyboardShortcut(.defaultAction)
            .prominentGlassButton()
            .disabled(isBusy || phase == .connected || (needsPassword && password.isEmpty))
    }

    /// What turned pairing away, and that it isn't Hermes's key (`pairingAccess`).
    private func accessCard(_ refusal: AccessRefusal) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(refusal.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                Text(refusal == .signInNeeded
                     ? String(localized: "It showed a sign-in page. Set up Access for this gateway, then the app pairs with Hermes's key as usual.")
                     : refusal.detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
            .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "lock.shield.fill")
                .foregroundStyle(Theme.warning)
                .frame(width: 26)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: .rect(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    /// The Access page for a gateway not saved yet: Pair checks again with what's on it.
    private var accessSheet: some View {
        NavigationStack {
            GatewayAccessPage(
                draft: Binding { access ?? GatewayAccessDraft() } set: { access = $0 },
                check: accessCheck, host: link.gateway.host() ?? address, gateway: link.gateway, name: link.name,
                checkAgain: checkAccess
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showsAccess = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") {
                        showsAccess = false
                        connect()
                    }
                    .disabled(access.map { $0.problem(savedSecret: savedAccessSecret, savedExtraHeaders: savedAccessHeaders) != nil } ?? true)
                }
            }
            // Pair has no symbol in the design yet, so the sheet keeps Cancel and Pair together in
            // a horizontal bar.
            .keepsHorizontalBar()
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    /// A gateway already saved at this address keeps its secret unless another is typed.
    private var savedAccessSecret: String? {
        app.existingBot(for: link).flatMap { app.accessSecret(for: $0) }
    }

    /// And its extra headers' values, for rows whose value isn't typed again.
    private var savedAccessHeaders: [String: String] {
        app.existingBot(for: link).map { app.accessHeaders(for: $0) } ?? [:]
    }

    /// Check Again on the Access page: reaches Hermes with the settings on screen, saving nothing.
    private func checkAccess() async {
        // A header row Pair would refuse is left out of what's sent, so a check couldn't speak for it.
        if access?.extraHeadersProblem(savedExtraHeaders: savedAccessHeaders) != nil {
            accessCheck = nil
            return
        }
        do {
            _ = try await app.verifyPairing(link, includingBotMode: false, access: access ?? GatewayAccessDraft())
            accessCheck = .passed
        } catch let failure as AppModel.PairingFailure {
            if let refusal = (failure.underlying as? HermesError)?.accessRefusal {
                accessCheck = .refused(refusal, host: link.gateway.host() ?? address)
            } else {
                accessCheck = nil
            }
        } catch {
            accessCheck = nil
        }
    }

    private func warning(_ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.warning)
                .frame(width: 26)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fact(_ text: LocalizedStringKey, symbol: String) -> some View {
        Label {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Theme.primaryText)
                .frame(width: 26) // symbols differ in width; keep the text aligned
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connect() {
        connect(includingBotMode: true)
    }

    private func connect(includingBotMode: Bool) {
        guard !isBusy, phase != .connected, !(needsPassword && includingBotMode && password.isEmpty) else { return }
        start(includingBotMode: includingBotMode)
    }

    private func start(includingBotMode: Bool) {
        connectTask?.cancel()
        phase = .connecting(.gateway)
        connectTask = Task {
            do {
                let pairing = try await app.verifyPairing(
                    link, password: password, includingBotMode: includingBotMode, access: access
                ) { step in
                    phase = .connecting(step)
                }
                phase = .connected
                if !isUpdate, allowsCelebrationMotion {
                    celebrations += 1
                    // Celebrate briefly before saving so the burst settles cleanly on first
                    // pairing. Under Reduce Motion, Low Power Mode, or updates, proceed at 0 ms.
                    try? await Task.sleep(for: .milliseconds(420))
                }
                do {
                    let saved = try app.save(pairing)
                    if isUpdate {
                        PairingArrivalStore.shared.markConsumed(saved.id)
                    }
                } catch {
                    app.storageError = error.localizedDescription
                }
                dismiss()
            } catch is CancellationError {
            } catch let failure as AppModel.PairingFailure {
                // A gateway that can't be reached may be one Local Network is off for (§5).
                let failure = failure.step == .gateway
                    ? AppModel.PairingFailure(step: .gateway, underlying: await LocalNetworkAccess.explaining(failure.underlying, reaching: link.gateway))
                    : failure
                guard !Task.isCancelled else { return }
                phase = describe(failure)
            } catch {
                let error = await LocalNetworkAccess.explaining(error, reaching: link.gateway)
                guard !Task.isCancelled else { return }
                phase = .failed(Problem.of(error, in: gatewayContext).inForm(botMode: false), botModeFailed: false)
            }
        }
    }

    /// This gateway and this device, for the words of its problems.
    private var gatewayContext: Problem.Context {
        var context = Problem.Context(link.gateway, name: link.name, device: .current)
        context.vpnUp = route?.vpnUp ?? TailscaleInterface.isUp()
        return context
    }

    /// The error card's presenter: Check Again walks the ladder against the link's address and
    /// key, and a ladder that finds nothing wrong pairs again. Bot Mode's Check Again pairs again.
    private func presenter(for problem: Problem, botModeFailed: Bool) -> ProblemPresenter {
        let retry: () -> Void = { connect() }
        guard !botModeFailed else {
            return ProblemPresenter(problem: problem, context: gatewayContext, onAction: { action in
                if action == .checkAgain { retry() }
            })
        }
        return ProblemPresenter(
            problem: problem, url: link.gateway, context: gatewayContext,
            environment: .gateway(link.gateway, apiKey: link.apiKey), onRecovered: retry)
    }

    /// Says which part failed, why and how to fix it, from the cause's own row.
    private func describe(_ failure: AppModel.PairingFailure) -> Phase {
        let host = link.gateway.host() ?? "the gateway"
        switch failure.step {
        case .gateway:
            let error = (failure.underlying as? URLError).map { HermesError.from(urlError: $0, host: host) }
                ?? failure.underlying as? HermesError
            if let refusal = error?.accessRefusal {
                accessCheck = .refused(refusal, host: host)
                if access == nil {
                    let existing = app.existingBot(for: link)
                    access = GatewayAccessDraft(
                        existing?.access, hasSavedSecret: savedAccessSecret != nil,
                        identity: existing.flatMap { app.clientIdentity(for: $0) },
                        savedHeaderNames: Set(savedAccessHeaders.keys)
                    )
                }
                return .accessRefused(refusal)
            }
            let problem = error.map { Problem.of($0, in: gatewayContext) } ?? Problem.of(failure.underlying, in: gatewayContext)
            return .failed(problem.inForm(botMode: false), botModeFailed: false)
        case .botMode:
            var context = link.backend.map { Problem.Context($0.url, place: .backend, name: link.name, device: .current) }
                ?? gatewayContext
            context.vpnUp = route?.vpnUp ?? TailscaleInterface.isUp()
            context.signIn = link.backend?.signIn
            return .failed(Problem.of(failure.underlying, in: context).inForm(botMode: true), botModeFailed: true)
        }
    }
}

#if os(iOS)
/// Half or full height for the sheet a link opens in; a scanned code's sheet keeps its own.
private struct SheetHeight: ViewModifier {
    let isOn: Bool
    @Binding var detent: PresentationDetent

    func body(content: Content) -> some View {
        if isOn {
            content.presentationDetents([.medium, .large], selection: $detent)
        } else {
            content
        }
    }
}
#endif
