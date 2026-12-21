import HermesKit
import SwiftUI

/// A gateway's pairing QR code, so an iPhone or iPad can connect by scanning it.
struct PairingSheet: View {
    let botID: UUID

    @Environment(AppModel.self) private var app
    @Environment(WindowRouter.self) private var router: WindowRouter?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    /// Built once, off the main thread: the link (one Keychain read) and its QR grid.
    @State private var content: Content?
    @State private var isRevealed = false
    /// 0 while hidden, animating to 1 as the code resolves from its centre.
    @State private var reveal = 0.0
    @State private var appeared = false
    /// Check Again counts up, which loads the code once more.
    @State private var attempt = 0
    @AccessibilityFocusState private var focusesCode: Bool

    private struct Content {
        let link: PairingLink?
        let matrix: QRMatrix?
        /// The Bot Mode backend left out because only this machine can reach it.
        let localBackend: BackendLink?
        /// For a gateway on this machine's loopback address: whether it answers over Tailscale.
        let reach: TailnetReach?
    }

    private struct Attempt: Equatable {
        let botID: UUID
        let count: Int
    }

    private var bot: BotConfiguration? { app.bots.first { $0.id == botID } }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if let content {
                    if let link = content.link, let matrix = content.matrix {
                        header(instructions: true)
                            .padding(.bottom, 24)
                        code(matrix)
                        details(link, localBackend: content.localBackend, overTailscale: content.reach.map { if case .reachable = $0 { true } else { false } } ?? false)
                            .padding(.top, 22)
                    } else if case .listensLocally(let address) = content.reach {
                        header(instructions: false)
                            .padding(.bottom, 12)
                        listensLocally(tailnetAddress: address)
                    } else if case .notAnswering(_, let behindServe) = content.reach {
                        header(instructions: false)
                            .padding(.bottom, 12)
                        notAnswering(behindServe: behindServe)
                    } else {
                        header(instructions: false)
                            .padding(.bottom, 12)
                        localOnly
                    }
                } else {
                    header(instructions: true)
                        .padding(.bottom, 24)
                    Spinner(size: .regular)
                        .frame(height: 272)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 34)
            .padding(.bottom, 12)
            .frame(maxWidth: 440)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .prominentGlassButton()
                .padding(.top, 10)
                .padding(.bottom, 18)
                .frame(maxWidth: .infinity)
                .background(Theme.canvas)
        }
        .background(Theme.canvas)
        #if os(macOS)
        // Its own size wherever it's shown (a chats window, the shorter Settings window): a scroll
        // view has no height of its own, so without one the sheet shrank to its title and Done.
        .frame(width: 460, height: 620)
        #endif
        .task(id: Attempt(botID: botID, count: attempt)) { await load() }
        // The code holds the API key: leaving the app (the switcher's snapshot, the Mac's
        // window behind others) hides it again.
        .onChange(of: scenePhase) { _, phase in
            guard phase != .active, isRevealed else { return }
            isRevealed = false
            reveal = 0
        }
        .onAppear {
            withAnimation(reduceMotion ? nil : .spring(response: 0.7, dampingFraction: 0.78)) { appeared = true }
            #if DEBUG
            // `-HERMES_OPEN_PAIRING reveal` (or `reveal:0.4`, frozen mid-resolve) for screenshot
            // and scan tests.
            if let value = UserDefaults.standard.string(forKey: "HERMES_OPEN_PAIRING"), value.hasPrefix("reveal") {
                isRevealed = true
                reveal = Double(value.split(separator: ":").last ?? "") ?? 1
            }
            #endif
        }
    }

    private func load() async {
        var full = app.pairingLink(for: botID)
        // A gateway on this Mac's loopback address pairs at its Tailscale address, once Hermes
        // answers there (`docs/connecting-and-voice.md` §2.1).
        var reach: TailnetReach?
        if let loopback = full, !loopback.isReachableFromOtherDevices {
            let backend = loopback.backend.flatMap { PairingLink.isLoopback($0.url) ? $0.url : nil }
            let result = await TailnetReach.check(gateway: loopback.gateway, backend: backend)
            reach = result
            if case .reachable(let address, let secure, let backendURL) = result {
                // Hermes 1.0 hands its session token to this Mac alone, so verify which local
                // token the served backend actually accepts before putting it in the code.
                let savedToken: String? = if let bot, case .sessionToken(let value)? = app.backendCredential(for: bot) {
                    value
                } else {
                    loopback.backendToken
                }
                let token: String? = if let backendURL {
                    await TailnetReach.verifiedSessionToken(for: backendURL, localBackend: backend, savedToken: savedToken)
                } else {
                    nil
                }
                full = loopback.at(host: address, scheme: secure ? "https" : nil, backend: backendURL, sessionToken: token)
            }
        }
        let link = full?.forOtherDevices
        let text = link.flatMap { $0.isReachableFromOtherDevices ? $0.url.absoluteString : nil }
        let matrix = await Task.detached(priority: .userInitiated) { text.flatMap(QRMatrix.init) }.value
        let localBackend = full?.backend != nil && link?.backend == nil ? full?.backend : nil
        // Check Again started a newer check: this one's requests were cut short, so its answer
        // isn't Hermes's.
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) {
            content = Content(link: matrix == nil ? nil : link, matrix: matrix, localBackend: localBackend, reach: reach)
        }
    }

    private func header(instructions: Bool) -> some View {
        VStack(spacing: 8) {
            Text("Pair a Device")
                .font(.title2.weight(.bold))
                .foregroundStyle(Theme.primaryText)
            if instructions {
                Text("Scan this code with the Camera app on your iPhone or iPad, or with Scan Pairing Code in Hermes.")
                    .font(.subheadline)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func code(_ matrix: QRMatrix) -> some View {
        ZStack {
            Color.white
            PairingCodeView(matrix: matrix)
                .padding(6)
                .accessibilityHidden(!isRevealed)
                .accessibilityFocused($focusesCode)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 272)
        // Hidden, the code is a soft mosaic too coarse to scan; revealed, it resolves outwards
        // from the Hermes badge.
        .modifier(PairingRevealEffect(progress: reveal))
        .clipShape(.rect(cornerRadius: 30, style: .continuous))
        .overlay {
            if !isRevealed {
                Button(action: showCode) {
                    Label("Show Code", systemImage: "eye")
                        .font(.headline)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                }
                .glassButton()
                .environment(\.colorScheme, .light)
                .accessibilityHint("The code holds your API key. Show it when you're ready to scan.")
                .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
        .scaleEffect(appeared ? 1 : 0.92)
        .opacity(appeared ? 1 : 0)
        .sensoryFeedback(.impact(weight: .light), trigger: isRevealed)
    }

    private func showCode() {
        withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.8)) {
            isRevealed = true
        }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.85)) {
            reveal = 1
        }
        focusesCode = true
    }

    private func details(_ link: PairingLink, localBackend: BackendLink?, overTailscale: Bool) -> some View {
        VStack(spacing: 10) {
            if let bot {
                HStack(spacing: 10) {
                    BotAvatar(bot: bot, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(bot.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                        Text(overTailscale ? Self.hostAndPort(link.gateway) : bot.displayAddress)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            if overTailscale {
                Label("Over Tailscale. Turn on Tailscale on your iPhone or iPad, signed in to the same tailnet.", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if link.backend != nil {
                Label(link.backend?.signIn == .password ? "Bot Mode included · asks for the password" : "Bot Mode included", systemImage: "face.smiling")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
            } else if let localBackend {
                Label("Bot Mode stays on this device: its backend (\(localBackend.displayAddress)) is a local address.", systemImage: "face.dashed")
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Anyone who scans this code can use your Hermes. Show it only to devices you own.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        }
    }

    private var localOnly: some View {
        VStack(spacing: 12) {
            Image(systemName: "network.slash")
                .font(.system(.largeTitle, weight: .light))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 4)
            Text("Other devices can't reach this address")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
            Text("\(bot?.displayAddress ?? "This gateway") only works on this machine. Turn on Tailscale on this Mac and your iPhone to pair over it, or give the gateway an address your iPhone can reach.")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if let bot, router != nil {
                    Button("Edit Gateway…") {
                        router?.sheet = .editGateway(bot)
                    }
                    .glassButton()
                }
                checkAgain
            }
            .padding(.top, 6)
        }
        .padding(.vertical, 24)
    }

    /// Tailscale is up, but Hermes listens on 127.0.0.1 only (its default `API_SERVER_HOST`), so
    /// nothing on the tailnet can reach it: the commands that change that.
    private func listensLocally(tailnetAddress: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "network.slash")
                .font(.system(.largeTitle, weight: .light))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 4)
            Text("Hermes only listens on this Mac")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
            Text("Tailscale is on (\(tailnetAddress)), but the gateway at \(bot?.displayAddress ?? "127.0.0.1") accepts connections from this Mac only. Share it on your tailnet with Tailscale Serve, then Check Again:")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            SetupCommand(command: Self.serveCommand(for: bot?.baseURL))
                .padding(.top, 2)
            Text("Only devices on your tailnet reach it, over HTTPS, and your API key still guards it. If the tailscale command is missing, turn on its command-line tool in Tailscale's settings.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Text("Without Tailscale Serve:")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.primaryText)
                .padding(.top, 8)
            VStack(spacing: 6) {
                SetupCommand(command: "hermes config set API_SERVER_HOST 0.0.0.0")
                SetupCommand(command: "hermes gateway restart")
            }
            Text("The gateway then listens on every network this Mac joins. Don't use this with Tailscale Serve on the same port.")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            checkAgain
                .padding(.top, 6)
        }
        .padding(.vertical, 12)
    }

    /// Tailscale is up, but the gateway doesn't answer on this Mac either: it's stopped, or still
    /// starting after a restart or an update. Starting it comes first; the code follows once it
    /// answers. Behind Tailscale Serve it has to listen on loopback: a 0.0.0.0 bind on Serve's port
    /// fails ("address already in use"), which a restart alone repeats.
    private func notAnswering(behindServe: Bool) -> some View {
        let address = bot?.displayAddress ?? "127.0.0.1"
        let port = bot?.baseURL.port ?? 8642
        return VStack(spacing: 12) {
            Image(systemName: "bolt.horizontal.circle")
                .font(.system(.largeTitle, weight: .light))
                .foregroundStyle(Theme.secondaryText)
                .padding(.bottom, 4)
            Text(behindServe ? "Hermes isn't answering behind Tailscale Serve" : "Hermes isn't answering on this Mac")
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .multilineTextAlignment(.center)
            Text(behindServe
                 ? "Tailscale Serve shares port \(String(port)) on your tailnet, but nothing answers at \(address). Keep the gateway on this Mac only, then Check Again:"
                 : "Nothing answers at \(address). After a restart or an update it can take a minute to come back. If it doesn't, start it, then Check Again:")
                .font(.subheadline)
                .foregroundStyle(Theme.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                if behindServe {
                    SetupCommand(command: "hermes config set API_SERVER_HOST 127.0.0.1")
                }
                SetupCommand(command: "hermes gateway restart")
            }
            .padding(.top, 2)
            checkAgain
                .padding(.top, 6)
        }
        .padding(.vertical, 12)
    }

    private var checkAgain: some View {
        Button("Check Again") { attempt += 1 }
            .glassButton()
    }

    /// Tailscale Serve for the gateway's port: https at this Mac's tailnet name, proxied to
    /// loopback. Leaves API_SERVER_HOST alone, which a 0.0.0.0 bind would collide with.
    static func serveCommand(for gateway: URL?) -> String {
        let port = gateway?.port ?? 8642
        let host = gateway.map { PairingLink.isLoopback($0) ? ($0.host(percentEncoded: true) ?? "127.0.0.1") : "127.0.0.1" } ?? "127.0.0.1"
        let target = host.contains(":") ? "[\(host)]" : host
        return "tailscale serve --bg --https=\(port) http://\(target):\(port)"
    }

    /// "100.101.102.103:8642", or "[fd7a:…]:8642".
    private static func hostAndPort(_ url: URL) -> String {
        let bare = url.host(percentEncoded: true) ?? ""
        let host = bare.contains(":") ? "[\(bare)]" : bare
        return url.port.map { "\(host):\($0)" } ?? host
    }
}
