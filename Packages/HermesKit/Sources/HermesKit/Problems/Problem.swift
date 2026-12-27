import Foundation
import HermesPush

/// A failure as the app shows it (`docs/errors.md` §2): what happened, why, how to fix it and
/// what to tap, in the catalog's words. Every error the app meets maps to one through
/// `Problem.of(_:in:)`, so a banner, a card and an error's own description never drift apart.
/// Details carry a domain and a code only: never a URL, a key or anything a person typed.
public struct Problem: Sendable, Equatable {
    /// The catalog chapter a row belongs to.
    public enum Family: String, Sendable {
        case connection, key, access, botMode, chat, voice, files, plugins, notifications, widgets
    }

    /// How the row reads: an error to fix, a state that settles by itself, or Hermes declining.
    public enum Tone: Sendable {
        case error, warning, refusal
    }

    /// Which Settings page Open Settings goes to.
    public enum SettingsPage: Sendable, Hashable {
        case app, localNetwork, mobileData, wifi
    }

    /// A web page an action may open. Only http and https pass (`WebLink`).
    public struct WebPage: Sendable, Hashable {
        public let url: URL

        public init?(_ url: URL) {
            guard WebLink.isWeb(url) else { return nil }
            self.url = url
        }
    }

    /// The buttons a row offers (`docs/errors.md` §2.2), the fixing one first.
    public enum Action: Sendable, Hashable {
        case checkAgain, tryAgain, retry
        case openSettings(SettingsPage)
        case editGateway, editBackend, editSignIn, signIn, access
        case importCertificate, replaceCertificate, update, scanCode, copySteps, copyDetails
        case learnMore(WebPage)
        case install, turnOn
        case reload, sendAgain, stopAgain, newChatWithMessage, setUpBotMode, addKey, chooseProvider
        /// Opens the gateway's editor on its Bot Mode link, for a feature only Bot Mode has.
        case linkBotMode
        /// The Mac app's own update check (Sparkle), for a fix only a newer app has.
        case checkForUpdates

        public var title: String {
            switch self {
            case .checkAgain: String(localized: "Check Again")
            case .tryAgain: String(localized: "Try Again")
            case .retry: String(localized: "Retry")
            case .openSettings: String(localized: "Open Settings")
            case .editGateway: String(localized: "Edit Gateway…")
            case .editBackend: String(localized: "Edit Backend…")
            case .editSignIn: String(localized: "Edit Sign-In…")
            case .signIn: String(localized: "Sign In…")
            case .access: String(localized: "Access…")
            case .importCertificate: String(localized: "Import…")
            case .replaceCertificate: String(localized: "Replace…")
            case .update: String(localized: "Update…")
            case .scanCode: String(localized: "Scan Code")
            case .copySteps: String(localized: "Copy Steps")
            case .copyDetails: String(localized: "Copy Details")
            case .learnMore: String(localized: "Learn More")
            case .install: String(localized: "Install")
            case .turnOn: String(localized: "Turn On")
            case .reload: String(localized: "Reload")
            case .sendAgain: String(localized: "Send Again")
            case .stopAgain: String(localized: "Stop Again")
            case .newChatWithMessage: String(localized: "New Chat with This Message")
            case .setUpBotMode: String(localized: "Set Up Bot Mode…")
            case .linkBotMode: String(localized: "Link Bot Mode…")
            case .addKey: String(localized: "Add Key…")
            case .chooseProvider: String(localized: "Choose a Provider…")
            case .checkForUpdates: String(localized: "Check for Updates…")
            }
        }
    }

    /// What Copy Details carries: the error's domain and code, the HTTP status and the method
    /// that failed. Nothing a person typed, no address and no key.
    public struct Detail: Sendable, Equatable {
        public let domain: String
        public let code: Int
        public var status: Int?
        public var method: String?
        /// The reason a socket close carried (`gateway_unavailable: <reason>`), on its own line.
        public var closeReason: String?
        /// The name for code a refusal gave instead of words (`use_session_mutation_model`), which
        /// the headline and cause never show.
        public var token: String?

        public init(
            domain: String, code: Int, status: Int? = nil, method: String? = nil, closeReason: String? = nil,
            token: String? = nil
        ) {
            self.domain = domain
            self.code = code
            self.status = status
            self.method = method
            self.closeReason = closeReason
            self.token = token
        }

        public var text: String {
            var parts = ["\(domain) \(code)"]
            if let status { parts.append("HTTP \(status)") }
            if let method { parts.append(method) }
            if let token { parts.append(token) }
            let line = parts.joined(separator: " · ")
            guard let closeReason else { return line }
            return line + "\ngateway_unavailable: \(closeReason)"
        }
    }

    /// The catalog id (`conn.dns`, `key.rejected`…).
    public let id: String
    public let family: Family
    public let tone: Tone
    /// No period, never "Error" or "Failed".
    public let headline: String
    /// One sentence, when the row has one.
    public let cause: String?
    /// One to three steps.
    public let fix: [String]
    public let actions: [Action]
    public let detail: Detail?
    /// What still works ("Chats still work.").
    public let fallback: String?
    /// The short cause for a "Needs you" status (`docs/errors.md` §5.3).
    public let status: String?
    /// The catalog section the row comes from, as code cites it ("§5.2").
    public let section: String

    /// The reason a 4513 close carried, which picks the Gateway check's words.
    public var closeReason: String? { detail?.closeReason }

    init(
        _ id: String, _ family: Family, _ section: String, tone: Tone = .error, headline: String,
        cause: String? = nil, fix: [String] = [], actions: [Action] = [], detail: Detail? = nil,
        fallback: String? = nil, status: String? = nil
    ) {
        self.id = id
        self.family = family
        self.section = section
        self.tone = tone
        self.headline = Self.sentenceCased(headline)
        self.cause = cause.map(Self.sentenceCased)
        self.fix = fix
        self.actions = actions
        self.detail = detail
        self.fallback = fallback
        self.status = status
    }

    /// A line that opens with the stand-in for a gateway with no name ("the gateway didn't
    /// accept the key") starts with a capital, like every other line (`docs/errors.md` §2). A
    /// host name keeps its own case.
    static func sentenceCased(_ line: String) -> String {
        let standIn = String(localized: "the gateway")
        guard line.hasPrefix(standIn), let first = line.first else { return line }
        return first.uppercased() + line.dropFirst()
    }

    /// The headline as a sentence, for places that show one line. A headline that already ends
    /// one, inside a closing quote or bracket too (`OpenRouter said: "No result."`), gets no
    /// second period.
    public var message: String {
        let ending = headline.reversed().drop { "\"'”’»)]".contains($0) }
        guard let last = ending.first, !".?!…:".contains(last) else { return headline }
        return headline + "."
    }

    /// The one button a one-line banner has room for (`ConnectionBanner`): the row's own fix
    /// when it is Edit Gateway or Open Settings, Try Again for a request that failed, and
    /// otherwise Check Again, since a connection that's down is a state to look at again
    /// (`docs/setup.md` §1), never Retry.
    public var bannerAction: Action {
        actions.first { action in
            switch action {
            case .editGateway, .openSettings, .checkAgain, .tryAgain: true
            default: false
            }
        } ?? .checkAgain
    }

    /// The cause and the fix as one paragraph, or nil when the row has neither.
    public var explanation: String? {
        let parts = ([cause].compactMap { $0 } + fix).filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The short status line: "Needs you · Key rejected".
    public var statusLine: String? {
        status.map { String(localized: "Needs you · \($0)") }
    }
}

// MARK: - Context

extension Problem {
    /// What the row names: the place that failed, its host and port, the gateway's name, this
    /// device, and what a check found out.
    public struct Context: Sendable, Equatable {
        /// The gateway's API server, or Bot Mode's backend (`hermes serve`).
        public enum Place: Sendable, Equatable {
            case gateway, backend
        }

        public var place: Place
        public var host: String?
        public var port: Int?
        /// The gateway's name as the person sees it.
        public var name: String?
        public var device: ClientApp.Device
        /// A VPN (Tailscale) was up when the name didn't resolve: MagicDNS isn't answering.
        public var vpnUp: Bool
        /// The profile in a `/p/<name>` address.
        public var profile: String?
        /// Bot Mode's sign-in, for its refusals.
        public var signIn: BackendLink.SignIn?
        /// The feature a newer Hermes adds, for a version gap.
        public var feature: String?
        /// The gateway's Hermes Agent version, when known.
        public var version: String?
        /// The socket method that failed, for details.
        public var method: String?

        public init(
            place: Place = .gateway, host: String? = nil, port: Int? = nil, name: String? = nil,
            device: ClientApp.Device = Context.thisDevice, vpnUp: Bool = false, profile: String? = nil,
            signIn: BackendLink.SignIn? = nil, feature: String? = nil, version: String? = nil, method: String? = nil
        ) {
            self.place = place
            self.host = host
            self.port = port
            self.name = name
            self.device = device
            self.vpnUp = vpnUp
            self.profile = profile
            self.signIn = signIn
            self.feature = feature
            self.version = version
            self.method = method
        }

        /// The context for an address: its host, its port (the scheme's when it names none) and
        /// the profile in a `/p/<name>` path.
        public init(_ url: URL, place: Place = .gateway, name: String? = nil, device: ClientApp.Device = Context.thisDevice) {
            self.init(place: place, host: url.host(), port: url.port ?? Self.defaultPort(url), name: name, device: device)
            let parts = url.path().split(separator: "/")
            if parts.count >= 2, parts[0] == "p" { profile = String(parts[1]) }
        }

        /// iPhone or Mac by the build; an iPad passes `.ipad` itself (HermesKit has no UIKit).
        public static var thisDevice: ClientApp.Device {
            #if os(macOS)
            .mac
            #else
            .iphone
            #endif
        }

        static func defaultPort(_ url: URL) -> Int? {
            switch url.scheme?.lowercased() {
            case "https", "wss": 443
            case "http", "ws": 80
            default: nil
            }
        }

        var deviceWord: String {
            switch device {
            case .iphone: String(localized: "iPhone")
            case .ipad: String(localized: "iPad")
            case .mac: String(localized: "Mac")
            }
        }

        /// The host, or the place's name when there's none.
        var hostWord: String {
            host.flatMap { $0.isEmpty ? nil : $0 }
                ?? (place == .backend ? String(localized: "Bot Mode's backend") : String(localized: "the gateway"))
        }

        var nameWord: String {
            name.flatMap { $0.isEmpty ? nil : $0 } ?? hostWord
        }

        /// The name resolved to a Tailscale address (100.64.0.0/10), whatever it looks like.
        public var resolvesToTailnet = false

        var isTailnet: Bool {
            if resolvesToTailnet { return true }
            guard let host else { return false }
            return HermesError.isTailnet(host) || Self.isShortName(host)
        }

        /// A dotless name such as `mac-mini`: on a device with Tailscale, a MagicDNS short name.
        static func isShortName(_ host: String) -> Bool {
            !host.isEmpty && !host.contains(".") && !host.contains(":") && host.lowercased() != "localhost"
        }
    }
}

/// Hashable so a row that holds one (a command card's failure, `CommandEntry`) stays Hashable:
/// two problems hash alike when they say the same thing.
extension Problem: Hashable {
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
        hasher.combine(headline)
        hasher.combine(cause)
    }
}

// MARK: - Mapping

extension Problem {
    /// The row for any error the app meets, named for `context`.
    public static func of(_ error: any Error, in context: Context = Context()) -> Problem {
        switch error {
        case let error as HermesError: return of(error, in: context)
        case let error as BackendClient.Failure: return of(error, in: context)
        case let error as GatewaySocket.Failure: return of(error, in: context)
        case let error as GatewayRPCError: return of(error, in: context)
        case let error as AppPushClient.Failure: return of(error, in: context)
        case let error as AppWidgetsClient.Failure: return widgetRead(error, bot: context.nameWord)
        case let error as KeychainStore.Failure: return keychainRead(error, in: context)
        case let error as FileRefusal: return fileRefused(error)
        case let error as SessionMutation.Refusal: return sessionRefused(error)
        case let error as URLError:
            return of(HermesError.from(urlError: error, host: context.host ?? ""), in: context)
        case is CancellationError:
            return Problem("app.cancelled", .chat, "§2.1", tone: .warning, headline: String(localized: "Stopped"))
        default:
            let failure = error as NSError
            return other(Detail(domain: failure.domain, code: failure.code), in: context)
        }
    }

    // MARK: HermesError

    public static func of(_ error: HermesError, in context: Context) -> Problem {
        var context = context
        switch error {
        case .unreachable(let host, _), .accessRefused(let host, _):
            if !host.isEmpty, context.host == nil { context.host = host }
        default: break
        }
        let problem = gatewayRow(error, in: context)
        guard context.place == .backend, problem.family == .connection else { return problem }
        return backendRow(problem, error: error, in: context)
    }

    private static func gatewayRow(_ error: HermesError, in context: Context) -> Problem {
        switch error {
        case .missingAPIKey:
            return Problem(
                "key.missing", .key, "§6.2",
                headline: String(localized: "No key for \(context.nameWord) on this \(context.deviceWord)"),
                fix: [String(localized: "Paste the gateway's API_SERVER_KEY in Edit Gateway, or scan its pairing code.")],
                actions: [.editGateway, .scanCode], status: String(localized: "No key"))
        case .keychainUnavailable(let status):
            return keychainRead(status.map { .unexpectedStatus($0) }, in: context)
        case .unauthorized:
            return keyRejected(in: context)
        case .notFound(let message):
            guard let message, !looksLikePage(message) else { return notHermes(in: context, detail: http(404)) }
            return serverError(status: 404, message: message, in: context)
        case .rateLimited:
            return Problem(
                "chat.rateLimited", .chat, "§8.1", tone: .warning,
                headline: String(localized: "Hermes is busy with other runs"),
                fix: [String(localized: "Try again in a moment.")], actions: [.tryAgain], detail: http(429))
        case .gatewayRestarting:
            return Problem(
                "conn.restarting", .connection, "§5.2", tone: .warning,
                headline: String(localized: "Hermes is restarting"),
                fix: [String(localized: "It connects again by itself in a moment.")], detail: http(503))
        case .requestTooLarge:
            return Problem(
                "chat.tooLarge", .chat, "§8.1", tone: .refusal,
                headline: String(localized: "That message is too large for Hermes (10 MB limit)"),
                fix: [String(localized: "Try fewer or smaller images.")], detail: http(413))
        case .server(let status, let code, let message):
            if let code, message == code, let words = HermesError.storeRefusals[code] {
                // The 503s (busy storage, a retiring runtime, a chat that moved) go through when sent again.
                return Problem(
                    "chat.refused", .chat, "§8.3", tone: .refusal, headline: words,
                    actions: error.isTransient ? [.tryAgain] : [], detail: http(status))
            }
            if error.isRefusal, let message {
                return Problem("chat.refused", .chat, "§8.3", tone: .refusal, headline: message, detail: http(status))
            }
            if BackendClient.Failure.busyStatuses.contains(status), message.map(looksLikePage) ?? true {
                return proxyError(status: status, in: context)
            }
            return serverError(status: status, message: message, in: context)
        case .unreachable(_, let reason):
            return unreachable(reason, in: context)
        case .invalidResponse(let detail):
            return invalidResponse(detail, in: context)
        case .unsupportedServer:
            return tooOld(in: context, detail: http(404))
        case .accessRefused(_, let refusal):
            return access(refusal, in: context)
        }
    }

    /// A §5 row seen on Bot Mode's backend: "Bot Mode: " in front, `hermes serve` in the fix,
    /// and chats still working (`docs/errors.md` §7.2 `bot.urlError`).
    private static func backendRow(_ problem: Problem, error: HermesError, in context: Context) -> Problem {
        var fix = problem.fix.map { $0.replacingOccurrences(of: "`hermes gateway`", with: "`hermes serve`") }
        if case .unreachable(_, .cannotConnect) = error {
            fix = [String(localized: "Run `hermes serve --host 0.0.0.0` on \(context.hostWord).")]
        }
        let actions = problem.actions.map { $0 == .editGateway ? Action.editBackend : $0 }
        // The prefix goes only where the headline doesn't already name Bot Mode (no host known).
        let prefixed = problem.id.hasPrefix("bot.") || problem.headline.contains(String(localized: "Bot Mode"))
            ? problem.headline : String(localized: "Bot Mode: \(problem.headline)")
        return Problem(
            problem.id, .botMode, "§7.2", tone: problem.tone, headline: prefixed, cause: problem.cause, fix: fix,
            actions: actions, detail: problem.detail, fallback: chatsStillWork, status: problem.status)
    }

    private static var chatsStillWork: String { String(localized: "Chats still work.") }

    // MARK: Connection (§5.2)

    static func unreachable(_ reason: HermesError.Reason, in context: Context) -> Problem {
        let host = context.hostWord
        let device = context.deviceWord
        let detail = Detail(domain: NSURLErrorDomain, code: reason.urlErrorCode)
        switch reason {
        case .offline:
            return Problem(
                "conn.offline", .connection, "§5.2", tone: .warning,
                headline: String(localized: "This \(device) is offline"),
                fix: [String(localized: "Connect to Wi-Fi or Mobile Data. Hermes connects again by itself.")], detail: detail)
        case .mobileDataOff:
            return Problem(
                "conn.mobileData", .connection, "§5.2", headline: String(localized: "Mobile Data is off for Hermes"),
                fix: [String(localized: "Turn on Mobile Data for Hermes in Settings, or join Wi-Fi.")],
                actions: [.openSettings(.mobileData), .checkAgain], status: String(localized: "Mobile Data off"))
        case .wifiOff:
            return Problem(
                "conn.wifi", .connection, "§5.2", headline: String(localized: "Wi-Fi is off for Hermes"),
                fix: [String(localized: "Allow Wi-Fi for Hermes in Settings, or use Mobile Data.")],
                actions: [.openSettings(.wifi), .checkAgain])
        case .localNetworkDenied:
            let fix = context.device == .mac
                ? String(localized: "In System Settings → Privacy & Security → Local Network, turn on Hermes.")
                : String(localized: "In Settings → Apps → Hermes, turn on Local Network.")
            return Problem(
                "conn.localNetwork", .connection, "§5.2", headline: String(localized: "Hermes can't use your local network"),
                cause: String(localized: "Local Network is off for Hermes, and \(host) is on the local network."),
                fix: [fix], actions: [.openSettings(.localNetwork), .checkAgain], status: String(localized: "Local Network off"))
        case .nameNotFound:
            let cause: String
            let fix: String
            if context.isTailnet {
                cause = context.vpnUp
                    ? String(localized: "MagicDNS isn't answering on this \(device).")
                    : String(localized: "This \(device) couldn't look up \(host). Tailscale is off on this \(device), or MagicDNS is off.")
                fix = String(localized: "Open Tailscale and turn it on. If it's on, turn on Use Tailscale DNS in its settings, or use the gateway's 100.x address in Edit Gateway.")
            } else {
                cause = String(localized: "No server by that name answered. The address may have a typo, or the name only works on another network.")
                fix = String(localized: "Check the address in Edit Gateway. For a `.local` or home-network name, use the computer's IP address.")
            }
            return Problem(
                "conn.dns", .connection, "§5.2", headline: String(localized: "Can't find \(host)"), cause: cause, fix: [fix],
                actions: [.checkAgain, .editGateway, .copyDetails], detail: detail)
        case .cannotConnect:
            return Problem(
                "conn.refused", .connection, "§5.2", headline: String(localized: "Hermes isn't answering at \(host)"),
                cause: context.port.map { String(localized: "The computer was found, but nothing accepted the connection on port \(String($0)).") }
                    ?? String(localized: "The computer was found, but nothing accepted the connection."),
                fix: gatewayFix(in: context), actions: [.checkAgain, .editGateway, .copyDetails], detail: detail)
        case .noRoute:
            let tailnet = context.isTailnet
            return Problem(
                "conn.unreachableHost", .connection, "§5.2",
                headline: String(localized: "\(host) can't be reached from this \(device)"),
                cause: tailnet
                    ? String(localized: "Tailscale is off on this \(device), or the computer running Hermes is offline in Tailscale.")
                    : String(localized: "There's no route to it: the network or a firewall blocks it."),
                fix: [tailnet
                    ? String(localized: "Turn on Tailscale here and check the computer shows as connected in Tailscale.")
                    : String(localized: "Join the same network as the gateway.")],
                actions: [.checkAgain, .copyDetails], detail: detail)
        case .timedOut:
            // A tailnet address with no tunnel up here goes out to the internet and never answers.
            // Only a real tailnet address or name: a short name that answered DNS with Tailscale
            // off is on the local network.
            if context.resolvesToTailnet || context.host.map(HermesError.isTailnet) == true, !context.vpnUp {
                return Problem(
                    "conn.timeout", .connection, "§5.2", tone: .warning,
                    headline: String(localized: "Tailscale is off on this \(device)"),
                    cause: String(localized: "\(host) is a Tailscale address, and Tailscale isn't connected on this \(device)."),
                    fix: [String(localized: "Open the Tailscale app, turn it on and sign in to the same tailnet as the computer running Hermes. Then Try Again.")],
                    actions: [.tryAgain, .copyDetails], detail: detail)
            }
            var fix = [String(localized: "Wake the computer running Hermes, and keep it from sleeping while you use the app.")]
            if context.isTailnet { fix.append(String(localized: "Check Tailscale is on, on both devices.")) }
            return Problem(
                "conn.timeout", .connection, "§5.2", tone: .warning, headline: String(localized: "\(host) didn't answer in time"),
                cause: String(localized: "The computer may be asleep, or a firewall is dropping the connection."),
                fix: fix, actions: [.tryAgain, .copyDetails], detail: detail)
        case .connectionLost:
            return Problem(
                "conn.lost", .connection, "§5.2", tone: .warning,
                headline: String(localized: "The connection to \(host) dropped"),
                fix: [String(localized: "Hermes reconnects by itself. Your chat is safe on the gateway.")],
                actions: [.tryAgain], detail: detail)
        case .certificate(let problem):
            let headline: String
            let fix: String
            switch problem {
            case .untrusted:
                headline = String(localized: "\(host)'s certificate isn't trusted")
                fix = String(localized: "Install the certificate's root on this \(device), or use the gateway's Tailscale https address, which has a trusted certificate.")
            case .expired:
                headline = String(localized: "\(host)'s certificate has expired")
                fix = String(localized: "Renew the certificate on the server in front of Hermes.")
            case .notYetValid:
                headline = String(localized: "\(host)'s certificate isn't valid yet")
                fix = String(localized: "Check the date and time on this \(device).")
            }
            return Problem(
                "conn.tls", .connection, "§5.2", headline: headline, fix: [fix], actions: [.checkAgain, .copyDetails],
                detail: detail, status: String(localized: "Certificate needed"))
        case .badResponse:
            return Problem(
                "conn.badResponse", .connection, "§5.2",
                headline: String(localized: "Something other than Hermes answered at \(host)"),
                cause: String(localized: "It didn't answer like a web server: the port may belong to another service."),
                fix: [String(localized: "Check the port in Edit Gateway. Hermes's API server listens on API_SERVER_PORT, 8642 unless changed.")],
                actions: [.editGateway, .copyDetails], detail: detail)
        case .tls:
            return Problem(
                "conn.tls", .connection, "§5.2", headline: String(localized: "Couldn't make a secure connection to \(host)"),
                cause: String(localized: "The secure connection (TLS) failed before Hermes answered."),
                fix: [String(localized: "Check the certificate and TLS settings on the server in front of Hermes, or use the gateway's Tailscale https address.")],
                actions: [.checkAgain, .copyDetails], detail: detail)
        case .insecure:
            return Problem(
                "conn.insecure", .connection, "§5.2", headline: String(localized: "Couldn't connect to \(host)"),
                cause: String(localized: "This connection must use HTTPS."),
                fix: [String(localized: "Use the gateway's https address in Edit Gateway.")],
                actions: [.editGateway, .copyDetails], detail: detail)
        case .other:
            return other(detail, in: context)
        }
    }

    /// `conn.other`: a failure the app has no row of its own for, with what its code means and
    /// its code. Never the gateway fix: the connection itself may have gone through.
    static func other(_ detail: Detail, in context: Context) -> Problem {
        let (cause, fix, edit) = otherWords(detail, in: context)
        return Problem(
            "conn.other", .connection, "§5.2", headline: String(localized: "Couldn't connect to \(context.hostWord)"),
            cause: cause, fix: [fix], actions: edit ? [.checkAgain, .editGateway, .copyDetails] : [.checkAgain, .copyDetails],
            detail: detail)
    }

    /// A `URLError` code's meaning in the app's words, its fix, and whether that fix is in Edit
    /// Gateway (`docs/errors.md` §5.2 "conn.other by code").
    private static func otherWords(_ detail: Detail, in context: Context) -> (cause: String, fix: String, edit: Bool) {
        let host = context.hostWord
        let code: URLError.Code? = detail.domain == NSURLErrorDomain ? URLError.Code(rawValue: detail.code) : nil
        switch code {
        case .cancelled?:
            return (String(localized: "The request stopped before it finished."), String(localized: "Try again."), false)
        case .badURL?, .unsupportedURL?:
            return (String(localized: "The address isn't one the app can open."),
                    String(localized: "Check the address in Edit Gateway. It starts with http:// or https://."), true)
        case .httpTooManyRedirects?, .redirectToNonExistentLocation?:
            return (String(localized: "\(host) sent the app on to another address it couldn't follow."),
                    String(localized: "Use the address Hermes answers at in Edit Gateway, not one that forwards to it."), true)
        case .cannotParseResponse?, .cannotDecodeRawData?, .cannotDecodeContentData?,
             .zeroByteResource?, .resourceUnavailable?:
            return (String(localized: "\(host) answered with something the app couldn't read."),
                    String(localized: "Check Again. If it keeps happening, check the proxy in front of Hermes."), false)
        case .userAuthenticationRequired?, .userCancelledAuthentication?:
            return (String(localized: "\(host) asked for a sign-in the app couldn't give."),
                    String(localized: "Set up the proxy's sign-in in Edit Gateway → Access."), true)
        case .clientCertificateRequired?, .clientCertificateRejected?:
            return (String(localized: "\(host) wants a client certificate this \(context.deviceWord) didn't send."),
                    String(localized: "Import the certificate you were given in Edit Gateway → Access."), true)
        case .dataLengthExceedsMaximum?:
            return (String(localized: "The answer was larger than the app accepts."),
                    String(localized: "Try again with less, such as a smaller file."), false)
        case .callIsActive?:
            return (String(localized: "A phone call is using this \(context.deviceWord)'s mobile connection."),
                    String(localized: "Try again after the call, or join Wi-Fi."), false)
        case .backgroundSessionWasDisconnected?, .backgroundSessionInUseByAnotherProcess?,
             .backgroundSessionRequiresSharedContainer?:
            return (String(localized: "The system stopped the app's background connection."),
                    String(localized: "Open Hermes and try again."), false)
        case .requestBodyStreamExhausted?:
            return (String(localized: "What the app was sending couldn't be sent again."), String(localized: "Try again."), false)
        case .cannotCreateFile?, .cannotOpenFile?, .cannotWriteToFile?, .cannotMoveFile?, .cannotRemoveFile?, .cannotCloseFile?:
            return (String(localized: "The app couldn't save what it downloaded."),
                    String(localized: "Free up space on this \(context.deviceWord) and try again."), false)
        default:
            return (String(localized: "The system reported an error the app has no explanation for yet."),
                    String(localized: "Check Again. If it keeps happening, copy the details into a bug report."), false)
        }
    }

    /// The steps for a gateway that doesn't answer (`docs/errors.md` §5.2 "Gateway fix").
    static func gatewayFix(in context: Context) -> [String] {
        [
            String(localized: "On the computer running Hermes, run `hermes gateway` with API_SERVER_ENABLED=true."),
            String(localized: "Set API_SERVER_HOST to an address this \(context.deviceWord) can reach: 0.0.0.0 or the Tailscale address, not 127.0.0.1."),
            String(localized: "Check that the port in Edit Gateway matches API_SERVER_PORT."),
        ]
    }

    static func notHermes(in context: Context, detail: Detail?) -> Problem {
        Problem(
            "conn.notHermes", .connection, "§5.2",
            headline: context.host.map { String(localized: "\($0) isn't a Hermes gateway") }
                ?? String(localized: "This address isn't a Hermes gateway"),
            cause: context.port.map { String(localized: "A web server answered on port \(String($0)), not Hermes.") }
                ?? String(localized: "A web server answered there, not Hermes."),
            fix: [String(localized: "Check the address and port in Edit Gateway.")],
            actions: [.editGateway, .copyDetails], detail: detail)
    }

    static func proxyError(status: Int, in context: Context) -> Problem {
        Problem(
            "conn.proxyError", .connection, "§5.2", tone: .warning,
            headline: String(localized: "The server in front of Hermes answered \(String(status))"),
            cause: status == 503
                ? String(localized: "It's unavailable right now.")
                : String(localized: "Hermes didn't answer it: `hermes gateway` may have stopped behind it."),
            fix: [String(localized: "Check `hermes gateway` is running on the computer behind the proxy.")],
            actions: [.tryAgain, .copyDetails], detail: http(status))
    }

    static func serverError(status: Int, message: String?, in context: Context) -> Problem {
        let message = message.map(firstLine).flatMap { $0.isEmpty ? nil : $0 }
        return Problem(
            message == nil ? "chat.server" : "conn.serverError", .connection, "§5.2",
            headline: message == nil
                ? String(localized: "Hermes ran into a problem (\(String(status)))")
                : String(localized: "Hermes couldn't do that"),
            cause: message,
            fix: [String(localized: "Try again. If it keeps happening, check the gateway's log with `hermes logs`.")],
            actions: [.tryAgain, .copyDetails], detail: http(status))
    }

    static func tooOld(in context: Context, detail: Detail?) -> Problem {
        Problem(
            "conn.tooOld", .connection, "§5.2", headline: String(localized: "\(context.nameWord) needs a newer Hermes"),
            cause: context.version.map { String(localized: "Its Hermes Agent \($0) is older than the app supports.") },
            fix: [updateFix], actions: [.update, .checkAgain], detail: detail, status: String(localized: "Update Hermes"))
    }

    static func versionGap(in context: Context, detail: Detail?) -> Problem {
        if context.place == .backend {
            return Problem(
                "bot.versionGap", .botMode, "§7.2",
                headline: String(localized: "\(context.feature ?? String(localized: "This")) needs a newer Hermes on \(context.hostWord)"),
                fix: [String(localized: "Run `hermes update` on \(context.hostWord), then restart `hermes serve`.")],
                actions: [.copyDetails], detail: detail, fallback: chatsStillWork, status: String(localized: "Update Hermes"))
        }
        return Problem(
            "conn.versionGap", .connection, "§5.2",
            headline: String(localized: "\(context.feature ?? String(localized: "This")) needs a newer Hermes"),
            fix: [updateFix], actions: [.update, .checkAgain], detail: detail, status: String(localized: "Update Hermes"))
    }

    static var updateFix: String {
        String(localized: "Update Hermes Agent: in Settings → Setup → Hermes Agent, or run `hermes update`, then `hermes gateway restart`.")
    }

    /// `chat.invalidWrap` for the app's own sentences, `conn.invalidResponse` for a reply that
    /// really fails to decode. Swift's decoding text never shows: it goes nowhere.
    static func invalidResponse(_ detail: String, in context: Context) -> Problem {
        if isSentence(detail) {
            return Problem("chat.invalidWrap", .chat, "§8.1", headline: detail, actions: [.tryAgain])
        }
        return Problem(
            "conn.invalidResponse", .connection, "§5.2", headline: String(localized: "Hermes answered in a way the app can't read"),
            cause: String(localized: "Hermes and the app may be out of step."),
            fix: [String(localized: "Update the app and Hermes Agent. If it keeps happening, send the details to support.")],
            actions: [.copyDetails], detail: Detail(domain: "HermesError.invalidResponse", code: 0, method: methodName(in: detail)))
    }

    // MARK: Keys and access (§6.2)

    static func keyRejected(in context: Context) -> Problem {
        if context.place == .backend { return botRefused(in: context) }
        var cause = String(localized: "The key on this \(context.deviceWord) doesn't match the gateway's API_SERVER_KEY.")
        if let profile = context.profile {
            cause = String(localized: "Profile addresses (/p/\(profile)) need that profile's own key.")
        }
        return Problem(
            "key.rejected", .key, "§6.2", headline: String(localized: "\(context.nameWord) didn't accept the key"), cause: cause,
            fix: [String(localized: "Copy API_SERVER_KEY from the gateway's .env file and paste it in Edit Gateway, or scan a new pairing code.")],
            actions: [.editGateway, .copyDetails], detail: http(401), status: String(localized: "Key rejected"))
    }

    /// `key.keychainRead`, or `bot.keychain` on the backend. A locked device says so: it isn't
    /// a missing key (`docs/errors.md` §4 #8).
    static func keychainRead(_ failure: KeychainStore.Failure?, in context: Context) -> Problem {
        var status: OSStatus?
        if case .unexpectedStatus(let code)? = failure { status = code }
        let detail = status.map { Detail(domain: NSOSStatusErrorDomain, code: Int($0)) }
        let locked = status == errSecInteractionNotAllowed
        if context.place == .backend {
            return Problem(
                "bot.keychain", .botMode, "§7.2", headline: String(localized: "Hermes couldn't read Bot Mode's sign-in"),
                fix: [locked ? String(localized: "Hermes connects when you unlock.") : keychainRetryFix],
                actions: [.tryAgain], detail: detail, fallback: chatsStillWork)
        }
        if locked {
            return Problem(
                "key.keychainRead", .key, "§6.2", tone: .warning,
                headline: String(localized: "Unlock this \(context.deviceWord) to connect"),
                fix: [String(localized: "Hermes connects when you unlock.")], detail: detail)
        }
        return Problem(
            "key.keychainRead", .key, "§6.2", headline: String(localized: "Hermes couldn't read \(context.nameWord)'s key"),
            fix: [keychainRetryFix], actions: [.tryAgain, .editGateway, .copyDetails], detail: detail)
    }

    private static var keychainRetryFix: String {
        String(localized: "Try again. If it keeps happening, paste the key again in Edit Gateway.")
    }

    /// `key.keychainWrite`: saving `what` ("the key", "the certificate") didn't go through.
    public static func keychainWrite(_ failure: KeychainStore.Failure, what: String, in context: Context = Context()) -> Problem {
        let status: OSStatus
        switch failure {
        case .unexpectedStatus(let code): status = code
        }
        let locked = status == errSecInteractionNotAllowed
        return Problem(
            "key.keychainWrite", .key, "§6.2", headline: String(localized: "Hermes couldn't save \(what) on this \(context.deviceWord)"),
            fix: [locked ? String(localized: "Unlock and try again.") : String(localized: "Try again. Your other gateways aren't affected.")],
            actions: [.tryAgain, .copyDetails], detail: Detail(domain: NSOSStatusErrorDomain, code: Int(status)))
    }

    static func access(_ refusal: AccessRefusal, in context: Context) -> Problem {
        let host = context.hostWord
        switch refusal {
        case .signInNeeded:
            return Problem(
                "access.signInNeeded", .access, "§6.2", headline: String(localized: "Sign in to reach \(context.nameWord)"),
                cause: String(localized: "An access gateway at \(host) stands in front of Hermes and asks for a sign-in."),
                fix: [String(localized: "Sign in, or add a service token in Edit Gateway → Access.")],
                actions: [.signIn, .access, .copyDetails], status: String(localized: "Sign-in needed"))
        case .signInExpired:
            return Problem(
                "access.signInExpired", .access, "§6.2", headline: String(localized: "Your sign-in to \(host) ended"),
                cause: String(localized: "It expired, or you're no longer allowed in."),
                fix: [String(localized: "Sign in again. Your chats are safe on the gateway.")],
                actions: [.signIn], status: String(localized: "Sign-in needed"))
        case .tokenRejected:
            return Problem(
                "access.tokenRejected", .access, "§6.2", headline: String(localized: "\(host) refused the service token"),
                cause: String(localized: "The client ID or secret is wrong, or the token isn't allowed for this application, or it expired."),
                fix: [String(localized: "Check the client ID and secret in Edit Gateway → Access against the access gateway's settings.")],
                actions: [.access, .copyDetails], status: String(localized: "Sign-in needed"))
        case .headersRejected:
            return Problem(
                "access.headersRejected", .access, "§6.2", headline: String(localized: "\(host) refused the app's headers"),
                cause: String(localized: "An extra header's name or value is wrong, or the access gateway doesn't allow them for this application."),
                fix: [String(localized: "Check the extra headers in Edit Gateway → Access against the access gateway's settings.")],
                actions: [.access, .copyDetails], status: String(localized: "Sign-in needed"))
        case .certificateNeeded:
            return Problem(
                "cert.needed", .access, "§6.2", headline: String(localized: "\(host) asks for a client certificate"),
                cause: String(localized: "A proxy in front of Hermes lets in only devices with one."),
                fix: [String(localized: "Import the .p12 or .pfx file you were given in Edit Gateway → Access.")],
                actions: [.importCertificate, .access], status: String(localized: "Certificate needed"))
        case .certificateRejected:
            return Problem(
                "cert.rejected", .access, "§6.2", headline: String(localized: "\(host) refused this certificate"),
                cause: String(localized: "It may be for another server, or revoked."),
                fix: [String(localized: "Import the certificate this proxy expects.")],
                actions: [.replaceCertificate, .copyDetails], status: String(localized: "Certificate needed"))
        case .certificateExpired(let date):
            return Problem(
                "cert.expired", .access, "§6.2",
                headline: String(localized: "The certificate for \(host) expired on \(date.formatted(date: .abbreviated, time: .omitted))"),
                fix: [String(localized: "Import a current one.")], actions: [.replaceCertificate],
                status: String(localized: "Certificate needed"))
        }
    }

    // MARK: Bot Mode (§7.2)

    public static func of(_ failure: BackendClient.Failure, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let host = context.hostWord
        switch failure {
        case .notHermes:
            return Problem(
                "bot.notHermes", .botMode, "§7.2", headline: context.port.map { String(localized: "\(host):\(String($0)) isn't Hermes's backend") }
                    ?? String(localized: "\(host) isn't Hermes's backend"),
                cause: String(localized: "Something else answered there."),
                fix: [String(localized: "Check the backend address in Edit Gateway. Hermes's backend usually listens on port 9119.")],
                actions: [.editBackend, .copyDetails], fallback: chatsStillWork)
        case .tokenNotFound:
            return Problem(
                "bot.tokenWithheld", .botMode, "§7.2", headline: String(localized: "Bot Mode needs the session token"),
                cause: String(localized: "Hermes 0.23 and later don't share the token with apps."),
                fix: [String(localized: "On the computer running Hermes, copy the token from webapp/session-token in its Hermes folder (usually ~/.hermes). In Edit Gateway, choose Session token and paste it.")],
                actions: [.signIn, .copySteps], fallback: chatsStillWork, status: String(localized: "Sign-in needed"))
        case .signInRequired:
            return botRefused(in: context)
        case .invalidCredentials:
            context.signIn = .password
            return botRefused(in: context)
        case .rateLimited:
            return Problem(
                "bot.rateLimited", .botMode, "§7.2", tone: .warning, headline: String(localized: "Too many sign-in attempts"),
                fix: [String(localized: "Hermes tries again in a minute.")], actions: [.tryAgain], detail: http(429),
                fallback: chatsStillWork)
        case .http(404, let message?) where HermesVersionGap.isMissingRoute(message):
            return versionGap(in: context, detail: http(404))
        case .http(let status, let message):
            if message == BackendClient.Failure.noSessionMessage {
                return Problem(
                    "bot.noSession", .botMode, "§7.2", headline: String(localized: "\(host) signed in but didn't start a session"),
                    fix: [String(localized: "Restart `hermes serve` on \(host), then try again.")],
                    actions: [.tryAgain, .copyDetails], detail: http(status), fallback: chatsStillWork)
            }
            if BackendClient.Failure.busyStatuses.contains(status), message.map(looksLikePage) ?? true {
                return backendRow(proxyError(status: status, in: context), error: .server(status: status, code: nil, message: nil), in: context)
            }
            if let message = message.map(firstLine), !message.isEmpty, !looksLikePage(message) {
                return Problem(
                    "bot.httpMessage", .botMode, "§7.2", headline: message, actions: [.retry, .copyDetails],
                    detail: http(status), fallback: chatsStillWork)
            }
            return Problem(
                "bot.httpBare", .botMode, "§7.2",
                headline: String(localized: "\(host) answered \(HTTPURLResponse.localizedString(forStatusCode: status)) (\(String(status)))"),
                actions: [.retry, .copyDetails], detail: http(status), fallback: chatsStillWork)
        }
    }

    /// `bot.refused` (and the socket's 4401): the backend turned Bot Mode's sign-in away.
    public static func botRefused(in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let host = context.hostWord
        let headline: String
        let cause: String
        switch context.signIn {
        case .password?:
            headline = String(localized: "\(host) refused Bot Mode's password")
            cause = String(localized: "The username or password is wrong.")
        case .token?:
            headline = String(localized: "\(host) refused Bot Mode's session token")
            cause = String(localized: "The token changed when Hermes restarted, or it was mistyped.")
        case .automatic?, nil:
            headline = String(localized: "\(host) refused Bot Mode's session token")
            cause = String(localized: "The backend wants a sign-in now.")
        }
        return Problem(
            "bot.refused", .botMode, "§7.2", headline: headline, cause: cause,
            fix: [String(localized: "Enter it again in Edit Gateway. Bot Mode stopped trying until you do.")],
            actions: [.editSignIn], detail: http(401), fallback: chatsStillWork, status: String(localized: "Sign-in needed"))
    }

    /// `bot.wrongServer`: Bot Mode's address answered as the gateway's API server, so no sign-in
    /// could ever work there. Retrying can't help, so the row offers Edit Backend… only.
    public static func botWrongServer(address: String, in context: Context) -> Problem {
        Problem(
            "bot.wrongServer", .botMode, "§7.2", headline: String(localized: "Bot Mode's address is the gateway, not its backend"),
            cause: String(localized: "\(address) answered as Hermes's API server."),
            fix: [String(localized: "In Edit Gateway, set Bot Mode's address to the backend, usually port 9119. On the computer running Hermes, run `hermes serve --host 0.0.0.0`.")],
            actions: [.editBackend], fallback: chatsStillWork, status: String(localized: "Wrong address"))
    }

    /// `bot.signInMissing`: Bot Mode signs in with a password or token, and none is saved here.
    public static func botSignInMissing(in context: Context) -> Problem {
        Problem(
            "bot.signInMissing", .botMode, "§7.2", headline: String(localized: "Sign in to Bot Mode on \(context.nameWord)"),
            cause: String(localized: "No sign-in is saved on this \(context.deviceWord)."),
            fix: [String(localized: "Add the password or session token in Edit Gateway.")],
            actions: [.signIn], fallback: chatsStillWork, status: String(localized: "Sign-in needed"))
    }

    /// `bot.busyGiveUp`: the backend took connections but answered nothing for 5 minutes. Says
    /// the last real error and its fix when there was one, and the gateway's own name.
    public static func botBusyGiveUp(last: Problem?, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let name = context.nameWord
        let cause = last.map { $0.cause ?? $0.message }
            ?? String(localized: "\(name) may be overloaded, or `hermes serve` stopped there.")
        let fix = last.map(\.fix).flatMap { $0.isEmpty ? nil : $0 }
            ?? [String(localized: "Check that `hermes serve` is running on \(name), then Retry.")]
        return Problem(
            "bot.busyGiveUp", .botMode, "§7.2", headline: String(localized: "Your Bots haven't answered for 5 minutes"),
            cause: cause, fix: fix, actions: [.retry, .copyDetails],
            detail: last?.detail ?? Detail(domain: "BotRoster", code: 300), fallback: chatsStillWork)
    }

    /// `bot.refreshSilent` and `bot.loadedHidden`: the quiet line above Bots already listed.
    public static func botRefreshLine(_ problem: Problem) -> String {
        String(localized: "Couldn't refresh your Bots · \(problem.status ?? problem.headline)")
    }

    /// That line's one button: the fix when only the person can make it (a sign-in, an address, a
    /// device setting), where reading the Bots again can't help. Retry for everything else, a page
    /// that isn't Hermes's included (`bot.notHermes`): the address listed these Bots before, so a
    /// proxy or a Wi-Fi sign-in page is likelier than a wrong one. With a fix, the line opens the
    /// whole card too.
    public var botRefreshAction: Action {
        guard let fix = buttons.primary else { return .retry }
        if case .openSettings = fix { return fix }
        return emphasis == .needsYou ? fix : .retry
    }

    /// The row with Check Again beside its fix, for the card behind that line: the fix may have
    /// been made on the computer running Hermes.
    public func withCheckAgain() -> Problem {
        guard !checksAgain else { return self }
        return Problem(
            id, family, section, tone: tone, headline: headline, cause: cause, fix: fix, actions: actions + [.checkAgain],
            detail: detail, fallback: fallback, status: status)
    }

    public static func of(_ failure: GatewaySocket.Failure, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let host = context.hostWord
        switch failure {
        case .timedOut(let method):
            return Problem(
                "bot.rpcTimeout", .botMode, "§7.2", tone: .warning, headline: String(localized: "Hermes didn't answer in time"),
                fix: [String(localized: "Try again. If it keeps happening, check that `hermes serve` is running on \(host).")],
                actions: [.tryAgain, .copyDetails], detail: Detail(domain: "GatewaySocket", code: 0, method: method),
                fallback: chatsStillWork)
        case .handshakeTimedOut:
            return Problem(
                "bot.handshake", .botMode, "§7.2", tone: .warning, headline: String(localized: "\(host) didn't answer in time"),
                fix: [String(localized: "Try again. If it keeps happening, check that `hermes serve` is running on \(host).")],
                actions: [.tryAgain, .copyDetails], detail: Detail(domain: "GatewaySocket", code: 1),
                fallback: chatsStillWork)
        case .notConnected, .missingExecutionGeneration:
            return Problem(
                "bot.closed", .botMode, "§7.2", tone: .warning, headline: String(localized: "Reconnecting…"),
                detail: Detail(domain: "GatewaySocket", code: failure == .notConnected ? 2 : 3), fallback: chatsStillWork)
        case .closed:
            switch failure.closeKind {
            case .signInRefused?:
                var refused = botRefused(in: context)
                refused = Problem(
                    "bot.close4401", .botMode, "§7.2", headline: refused.headline, cause: refused.cause, fix: refused.fix,
                    actions: refused.actions, detail: Detail(domain: "GatewaySocket.close", code: 4401),
                    fallback: chatsStillWork, status: refused.status)
                return refused
            case .originRefused?:
                return Problem(
                    "bot.close4403", .botMode, "§7.2",
                    headline: String(localized: "\(host) didn't allow this \(context.deviceWord)'s connection"),
                    cause: String(localized: "Hermes's backend accepts connections only from its own host or allowed origins, and only for the Bot this device signed in to. Check Again signs in for the Bot you picked."),
                    fix: [
                        String(localized: "On \(host), let other devices connect: `hermes serve --host 0.0.0.0`"),
                        String(localized: "Or add this \(context.deviceWord)'s address to the backend's allowed origins. Bot Mode stops retrying until you Check Again."),
                    ],
                    actions: [.checkAgain, .copyDetails], detail: Detail(domain: "GatewaySocket.close", code: 4403),
                    fallback: chatsStillWork, status: String(localized: "connection not allowed"))
            case .gatewayUnavailable(let reason)?:
                return gatewayUnavailable(reason: reason, in: context)
            case .lost?, nil:
                return Problem(
                    "bot.closed", .botMode, "§7.2", tone: .warning, headline: String(localized: "Reconnecting…"),
                    detail: Detail(domain: "GatewaySocket", code: 4), fallback: chatsStillWork)
            }
        }
    }

    /// `bot.close4513`: Hermes answered, but its gateway isn't running (`docs/errors.md` §7.5).
    /// A gateway on its way up is `bot.gatewayStarting`, which retries by itself; a stopped one
    /// waits for Check Again.
    public static func gatewayUnavailable(reason: String?, in context: Context) -> Problem {
        var context = context
        context.place = .backend
        let host = context.hostWord
        let detail = Detail(domain: "GatewaySocket.close", code: 4513, closeReason: reason)
        if let reason, SessionRelay.isStarting(reason) {
            return Problem(
                "bot.gatewayStarting", .botMode, "§7.5", tone: .warning,
                headline: String(localized: "\(host)'s gateway is starting"),
                cause: String(localized: "Hermes answered, and its gateway is on its way up. Bot Mode connects as soon as it's running."),
                actions: [.checkAgain], detail: detail,
                fallback: String(localized: "Chats you already have stay on this \(context.deviceWord)."))
        }
        return Problem(
            "bot.close4513", .botMode, "§7.5",
            headline: String(localized: "\(host)'s gateway isn't running"),
            cause: String(localized: "Bot Mode reached Hermes on \(host), but its gateway isn't running, so Bots can't answer. Nothing was sent."),
            fix: [
                String(localized: "On \(host), start the gateway: `hermes gateway start`"),
                String(localized: "Bot Mode connects again once it's running. Check Again to try now."),
            ],
            actions: [.checkAgain, .copySteps, .copyDetails], detail: detail)
    }

    /// `chat.rpcFallback` for a socket refusal the app has no row for; a missing method is a
    /// version gap.
    public static func of(_ error: GatewayRPCError, in context: Context) -> Problem {
        let detail = Detail(
            domain: "GatewayRPCError", code: error.code, method: context.method, token: MachineToken.token(in: error.message))
        if error.code == -32601 {
            var context = context
            context.place = .backend
            return versionGap(in: context, detail: detail)
        }
        if error.code == 5035 {
            return Problem(
                "conn.restarting", .connection, "§5.2", tone: .warning, headline: String(localized: "Hermes is restarting"),
                fix: [String(localized: "It connects again by itself in a moment.")], detail: detail)
        }
        let known = error.errorDescription ?? error.message
        if known != error.message {
            return Problem("chat.refused", .chat, "§8.3", tone: .refusal, headline: known, detail: detail)
        }
        return Problem(
            "chat.rpcFallback", .chat, "§8.1", tone: .refusal, headline: String(localized: "Hermes refused this (\(String(error.code)))"),
            cause: refusalWords(error.message), actions: [.copyDetails], detail: detail)
    }

    /// The first line of what a refusal said, as a person can read it: a name for code becomes
    /// plain words, and hidden characters show.
    static func refusalWords(_ message: String) -> String {
        let line = firstLine(message)
        return MachineToken.words(for: line) ?? VisibleText.of(line)
    }

    // MARK: Notifications, widgets, voice and plugins

    public static func of(_ failure: AppPushClient.Failure, in context: Context) -> Problem {
        switch failure {
        case .notInstalled:
            return Problem(
                "push.notInstalled", .notifications, "§13.1", tone: .warning,
                headline: String(localized: "Needs the Hermes app plugin to send notifications"),
                actions: [.update, .checkAgain], detail: Detail(domain: "AppPushClient", code: 4018))
        case .refused(let words):
            let words = firstLine(words)
            return Problem(
                "push.refused", .notifications, "§13.1", tone: .refusal,
                headline: words.isEmpty
                    ? String(localized: "The app's push plugin refused without saying why")
                    : String(localized: "The app's push plugin on \(context.nameWord) refused: \(words)"),
                actions: [.checkAgain, .copyDetails], detail: Detail(domain: "AppPushClient", code: 1))
        case .malformed:
            return Problem(
                "push.malformed", .notifications, "§13.1",
                headline: String(localized: "The Hermes app plugin answered in a way this app doesn't understand"),
                actions: [.checkAgain], detail: Detail(domain: "AppPushClient", code: 2))
        }
    }

    /// `widget.readFailed`: the widgets plugin on `bot` couldn't be checked.
    public static func widgetRead(_ failure: AppWidgetsClient.Failure, bot: String) -> Problem {
        let cause: String
        let code: Int
        switch failure {
        case .notInstalled:
            cause = String(localized: "The Hermes widgets plugin isn't installed there.")
            code = 4018
        case .refused(let words):
            let words = firstLine(words)
            cause = words.isEmpty ? String(localized: "The widgets plugin refused without saying why.") : words
            code = 1
        case .malformed:
            cause = String(localized: "The widgets plugin answered in a way this app doesn't understand.")
            code = 2
        }
        return Problem(
            "widget.readFailed", .widgets, "§13.3", headline: String(localized: "Couldn't check widgets on \(bot)"),
            cause: cause, actions: [.checkAgain], detail: Detail(domain: "AppWidgetsClient", code: code))
    }

    /// `voice.transcribeFailed`: the gateway couldn't transcribe a voice message, with its reason.
    public static func transcription(_ error: any Error) -> Problem {
        let failure = error as NSError
        return Problem(
            "voice.transcribeFailed", .voice, "§9.3", headline: String(localized: "Couldn't transcribe it"),
            cause: VoiceTranscription.reason(error), actions: [.tryAgain],
            detail: Detail(domain: failure.domain, code: failure.code))
    }

    /// `plugin.install…`: an install Hermes refused, in the failure's own words; a transport
    /// failure is the §5 row for the gateway instead.
    public static func pluginInstall(_ failure: PluginInstallFailure, gateway: String) -> Problem {
        Problem(
            "plugin.install", .plugins, "§11.1", headline: failure.words(gateway: gateway), actions: failure.actions,
            detail: Detail(domain: "GatewayRPCError", code: 5026))
    }

    // MARK: The Mac welcome (§5.2)

    /// `conn.welcomeOther`: the port Hermes Agent recorded answers, but from another process.
    public static func welcomeOther(port: Int) -> Problem {
        Problem(
            "conn.welcomeOther", .connection, "§5.2", headline: String(localized: "Another app is using port \(String(port))"),
            cause: String(localized: "Something other than Hermes Agent is answering there."),
            fix: [String(localized: "Quit it, or set API_SERVER_PORT to another port and restart Hermes Agent.")],
            actions: [.checkAgain])
    }

    /// `conn.welcomeNoKey`: Hermes Agent on this Mac runs without `API_SERVER_KEY`.
    public static var welcomeNoKey: Problem {
        Problem(
            "conn.welcomeNoKey", .connection, "§5.2", headline: String(localized: "Hermes Agent on this Mac has no API key"),
            fix: [String(localized: "Set API_SERVER_KEY in Hermes's .env file, run `hermes gateway restart`, then Look Again.")],
            actions: [.checkAgain])
    }

    // MARK: Pairing and Edit Gateway (§6)

    /// The row as a form shows it under its own fields: the pairing sheet (`pair.botMode`,
    /// `pair.genericCatch`) and Edit Gateway (`editor.noDiagnosis`, `editor.botMode`). The fields
    /// are on screen, so edits and Scan Code have nowhere else to go, and Try Again, Save and
    /// Connect Without Bot Mode are the form's own buttons. A Bot Mode row says chats work without it.
    public func inForm(botMode: Bool) -> Problem {
        let kept = actions.filter { action in
            switch action {
            case .checkAgain, .openSettings, .update, .copySteps, .copyDetails, .learnMore: true
            default: false
            }
        }
        return Problem(
            id, family, section, tone: tone, headline: headline, cause: cause, fix: fix, actions: kept, detail: detail,
            fallback: botMode ? String(localized: "Chats work without Bot Mode.") : fallback, status: status)
    }

    // MARK: A Bot's chat (§7.2)

    /// The row as a Bot's own chat shows it. "Chats still work." reads there as if this chat did,
    /// so the line names the chats that do, and a refused sign-in says what this one waits for.
    public func inBotChat() -> Problem {
        guard family == .botMode, fallback == Self.chatsStillWork else { return self }
        let needsSignIn = actions.contains(.signIn) || actions.contains(.editSignIn)
        return Problem(
            id, family, section, tone: tone, headline: headline, cause: cause, fix: fix, actions: actions, detail: detail,
            fallback: needsSignIn
                ? String(localized: "Gateway chats still work. Sign in to Bot Mode to message here.")
                : String(localized: "Gateway chats still work."),
            status: status)
    }

    /// Whether a busy Mac is why the composer waits (`bot.composer`). A sign-in that's needed
    /// wins: Bot Mode and the access gateway stay shut until the person signs in, however busy
    /// the Mac is.
    public static func waitsOnBusyMac(
        isOffline: Bool, isBusy: Bool, botModeNeedsSignIn: Bool, accessNeedsSignIn: Bool
    ) -> Bool {
        isOffline && isBusy && !botModeNeedsSignIn && !accessNeedsSignIn
    }

    /// `access.draft`: a service token that can't be sent as typed, said under Edit Gateway's
    /// fields, where Access is the row above it.
    public static func accessDraft(_ message: String) -> Problem {
        Problem("access.draft", .access, "§6.2", headline: message.hasSuffix(".") ? String(message.dropLast()) : message)
    }

    // MARK: Helpers

    static func http(_ status: Int) -> Detail {
        Detail(domain: "HTTP", code: status, status: status)
    }

    static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// An HTML page (a web server's or a proxy's), not Hermes's words.
    static func looksLikePage(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200).lowercased()
        return head.hasPrefix("<") || head.contains("<html") || head.contains("<!doctype")
    }

    /// One of the app's own finished sentences wrapped as an invalid response (`chat.invalidWrap`),
    /// rather than a method name or a decoder's detail.
    static func isSentence(_ text: String) -> Bool {
        guard let first = text.first, first.isUppercase, let last = text.last, ".?".contains(last) else { return false }
        return text.contains(" ") && !text.contains("DecodingError") && !text.contains("keyNotFound")
    }

    /// The method or route a decode failure names ("session.create", "/health"), for details.
    static func methodName(in detail: String) -> String? {
        let word = detail.split(whereSeparator: { $0 == " " || $0 == ":" }).first.map(String.init) ?? ""
        let shaped = word.allSatisfy { $0.isLetter || $0.isNumber || "._/-".contains($0) }
        return !word.isEmpty && shaped && (word.contains(".") || word.hasPrefix("/")) ? word : nil
    }
}

extension HermesError.Reason {
    /// The `URLError` code a reason stands for, for details.
    var urlErrorCode: Int {
        switch self {
        case .offline: URLError.notConnectedToInternet.rawValue
        case .mobileDataOff, .wifiOff: URLError.dataNotAllowed.rawValue
        case .localNetworkDenied, .cannotConnect, .noRoute: URLError.cannotConnectToHost.rawValue
        case .timedOut: URLError.timedOut.rawValue
        case .connectionLost: URLError.networkConnectionLost.rawValue
        case .insecure: URLError.appTransportSecurityRequiresSecureConnection.rawValue
        case .tls: URLError.secureConnectionFailed.rawValue
        case .certificate(.untrusted): URLError.serverCertificateUntrusted.rawValue
        case .certificate(.expired): URLError.serverCertificateHasBadDate.rawValue
        case .certificate(.notYetValid): URLError.serverCertificateNotYetValid.rawValue
        case .nameNotFound: URLError.cannotFindHost.rawValue
        case .badResponse: URLError.badServerResponse.rawValue
        case .other(let code): code
        }
    }
}
