import Foundation
import Network

/// Finds why a gateway or Bot Mode's backend can't be reached, one step at a time
/// (`docs/errors.md` §3.1, the connection ladder): the network path, the name lookup, a TCP
/// connect, TLS, whether Hermes answers, and the sign-in. The first step that fails names the
/// cause as a `Problem`; the steps after it are skipped. Nothing here starts a model call.
///
/// A newer run, or `cancel()`, supersedes the one in flight (`AGENTS.md`: an async start that can
/// be stopped halfway carries a generation number), and the superseded run returns nil.
public actor ConnectionCheck {
    public enum Step: String, Sendable, CaseIterable {
        case network, nameLookup, connect, tls, answer, signIn
        /// Bot Mode's gateway (4513): no check walks it; only the close that found it shows it.
        case gateway

        /// The steps a check walks, in order.
        public static let walked: [Step] = [.network, .nameLookup, .connect, .tls, .answer, .signIn]
    }

    public enum Outcome: Sendable, Equatable {
        case ok
        case failed(Problem)
        case skipped
    }

    public struct StepResult: Sendable, Equatable {
        public var step: Step
        public var outcome: Outcome
    }

    public struct Report: Sendable, Equatable {
        public var steps: [StepResult]
        /// The host is on a tailnet: a `*.ts.net` or MagicDNS short name, or a name that resolved
        /// to 100.64.0.0/10.
        public var tailnet: Bool

        /// The first failure's cause, or nil when every step that ran passed.
        public var problem: Problem? {
            for result in steps { if case .failed(let problem) = result.outcome { return problem } }
            return nil
        }

        public func outcome(of step: Step) -> Outcome? {
            steps.first { $0.step == step }?.outcome
        }
    }

    /// What the network path looked like (`NWPath`) when the check ran.
    public struct PathSnapshot: Sendable, Equatable {
        public enum Status: Sendable, Equatable {
            case online, offline, mobileDataOff, wifiOff, localNetworkDenied
        }

        public var status: Status
        /// Tailscale is up: a `utun` holds a tailnet address (`TailscaleInterface`).
        public var vpnUp: Bool

        public init(status: Status, vpnUp: Bool = false) {
            self.status = status
            self.vpnUp = vpnUp
        }
    }

    public enum Resolution: Sendable, Equatable {
        case addresses([String])
        case notFound
        case timedOut
    }

    /// Each step's probe, injectable so tests run without a network. A probe returns nil when its
    /// step passed; `signIn` is nil when there's nothing to sign in with, and the step is skipped.
    public struct Environment: Sendable {
        public var path: @Sendable () async -> PathSnapshot
        public var resolve: @Sendable (_ host: String) async -> Resolution
        public var connect: @Sendable (_ host: String, _ port: Int) async -> HermesError.Reason?
        public var tls: @Sendable (_ host: String, _ port: Int) async -> HermesError.Reason?
        public var answer: @Sendable (_ context: Problem.Context) async -> Problem?
        public var signIn: (@Sendable (_ context: Problem.Context) async -> Problem?)?

        public init(
            path: @escaping @Sendable () async -> PathSnapshot,
            resolve: @escaping @Sendable (_ host: String) async -> Resolution,
            connect: @escaping @Sendable (_ host: String, _ port: Int) async -> HermesError.Reason?,
            tls: @escaping @Sendable (_ host: String, _ port: Int) async -> HermesError.Reason?,
            answer: @escaping @Sendable (_ context: Problem.Context) async -> Problem?,
            signIn: (@Sendable (_ context: Problem.Context) async -> Problem?)? = nil
        ) {
            self.path = path
            self.resolve = resolve
            self.connect = connect
            self.tls = tls
            self.answer = answer
            self.signIn = signIn
        }
    }

    private let url: URL
    private let context: Problem.Context
    private let environment: Environment
    private var generation = 0
    private var running: Task<Report?, Never>?

    public init(url: URL, context: Problem.Context? = nil, environment: Environment) {
        self.url = url
        self.context = context ?? Problem.Context(url)
        self.environment = environment
    }

    /// Runs every step in order. Nil when a newer run or `cancel()` superseded this one, or the
    /// caller's task was cancelled.
    public func run(onStep: (@Sendable (StepResult) -> Void)? = nil) async -> Report? {
        generation += 1
        let mine = generation
        running?.cancel()
        let task = Task { await self.steps(generation: mine, onStep: onStep) }
        running = task
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func cancel() {
        generation += 1
        running?.cancel()
        running = nil
    }

    private func isCurrent(_ mine: Int) -> Bool {
        generation == mine && !Task.isCancelled
    }

    private func steps(generation mine: Int, onStep: (@Sendable (StepResult) -> Void)?) async -> Report? {
        var context = context
        let host = context.host ?? ""
        let port = context.port ?? 80
        var results: [StepResult] = []
        var failed = false

        func record(_ step: Step, _ outcome: Outcome) {
            let result = StepResult(step: step, outcome: outcome)
            results.append(result)
            if case .failed = outcome { failed = true }
            onStep?(result)
        }
        func unreachable(_ reason: HermesError.Reason) -> Outcome {
            .failed(Problem.of(HermesError.unreachable(host: host, reason: reason), in: context))
        }
        func report() -> Report {
            for step in Step.walked where !results.contains(where: { $0.step == step }) {
                record(step, .skipped)
            }
            return Report(steps: results, tailnet: context.isTailnet)
        }

        // 1. The network path. Offline skips everything after it: no other step can say more.
        let path = await environment.path()
        guard isCurrent(mine) else { return nil }
        context.vpnUp = path.vpnUp
        switch path.status {
        case .online: record(.network, .ok)
        case .offline: record(.network, unreachable(.offline))
        case .mobileDataOff: record(.network, unreachable(.mobileDataOff))
        case .wifiOff: record(.network, unreachable(.wifiOff))
        case .localNetworkDenied: record(.network, unreachable(.localNetworkDenied))
        }
        if failed { return report() }

        // 2. The name. An address needs no lookup; a Tailscale address flags the tailnet.
        if Self.isAddress(host) {
            context.resolvesToTailnet = HermesError.isTailnet(host)
            record(.nameLookup, .ok)
        } else {
            let resolution = await environment.resolve(host)
            guard isCurrent(mine) else { return nil }
            switch resolution {
            case .addresses(let addresses):
                context.resolvesToTailnet = addresses.contains { HermesError.isTailnet($0) }
                record(.nameLookup, .ok)
            case .notFound, .timedOut:
                record(.nameLookup, unreachable(.nameNotFound))
            }
        }
        if failed { return report() }

        // 3. Something accepts a connection on the port.
        let connect = await environment.connect(host, port)
        guard isCurrent(mine) else { return nil }
        record(.connect, connect.map(unreachable) ?? .ok)
        if failed { return report() }

        // 4. TLS, for https only.
        if Self.isSecure(url) {
            let tls = await environment.tls(host, port)
            guard isCurrent(mine) else { return nil }
            record(.tls, tls.map(unreachable) ?? .ok)
            if failed { return report() }
        }

        // 5. Hermes answered, and it's the part of Hermes this address is meant to be.
        let answer = await environment.answer(context)
        guard isCurrent(mine) else { return nil }
        record(.answer, answer.map(Outcome.failed) ?? .ok)
        if failed { return report() }

        // 6. The key or the sign-in, when there's one to check.
        if let signIn = environment.signIn {
            let problem = await signIn(context)
            guard isCurrent(mine) else { return nil }
            record(.signIn, problem.map(Outcome.failed) ?? .ok)
        }
        return report()
    }

    static func isSecure(_ url: URL) -> Bool {
        ["https", "wss"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Whether this device can't look the name up; an address never is.
    static func cannotFind(_ host: String, resolve: @Sendable (String) async -> Resolution) async -> Bool {
        guard !host.isEmpty, !isAddress(host) else { return false }
        switch await resolve(host) {
        case .addresses: return false
        case .notFound, .timedOut: return true
        }
    }

    /// An IPv4 or IPv6 literal, which needs no lookup.
    static func isAddress(_ host: String) -> Bool {
        IPv4Address(host) != nil || IPv6Address(host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))) != nil
    }
}

// MARK: - The real probes

extension ConnectionCheck.Environment {
    /// How long each network probe waits before it calls the step timed out.
    public static let probeTimeout: Duration = .seconds(5)

    /// The gateway's API server: `/health` says whether Hermes answers, and `/v1/capabilities`
    /// with the key whether it accepts the key (`chk.identity`, `chk.key`).
    public static func gateway(_ url: URL, apiKey: String?) -> Self {
        var signIn: (@Sendable (Problem.Context) async -> Problem?)?
        if let apiKey, !apiKey.isEmpty {
            signIn = { context in
                // One return, not one in the `do` and one in its `catch` (`Result.awaiting`).
                let problem: Problem?
                do {
                    _ = try await HermesClient(baseURL: url, apiKey: apiKey).capabilities()
                    problem = nil
                } catch {
                    problem = Problem.of(error, in: context)
                }
                return problem
            }
        }
        return .live(
            answer: { context in
                let problem: Problem?
                do {
                    let health = try await HermesClient(baseURL: url, apiKey: "").health()
                    if let platform = health.platform, platform != "hermes-agent" {
                        problem = Problem.notHermes(in: context, detail: nil)
                    } else {
                        problem = nil
                    }
                } catch {
                    problem = Problem.of(error, in: context)
                }
                return problem
            },
            signIn: signIn
        )
    }

    /// Bot Mode's backend: `/api/status` says whether it's Hermes's backend, and the latest chat
    /// read with its credential whether the sign-in works (`chk.identity`, `chk.botSignIn`).
    ///
    /// A client with no password or token has nothing to ask with, which is no refusal: `saved` reads
    /// the Keychain again then, throwing when it can't be read. One found there passes, since the
    /// recovery connects with it.
    public static func backend(
        _ client: BackendClient, signsIn: Bool, saved: (@Sendable () async throws -> BackendCredential?)? = nil
    ) -> Self {
        var signIn: (@Sendable (Problem.Context) async -> Problem?)?
        if signsIn {
            signIn = { context in
                // One return, not one in the `do` and one in its `catch` (`Result.awaiting`).
                let problem: Problem?
                do {
                    if await client.credential == nil, let method = context.signIn, method != .automatic {
                        problem = try await saved?() == nil ? Problem.botSignInMissing(in: context) : nil
                    } else {
                        try await client.checkSignIn()
                        problem = nil
                    }
                } catch {
                    problem = Problem.of(error, in: context)
                }
                return problem
            }
        }
        return .live(
            answer: { context in
                let problem: Problem?
                do {
                    _ = try await client.status()
                    problem = nil
                } catch {
                    problem = Problem.of(error, in: context)
                }
                return problem
            },
            signIn: signIn
        )
    }

    static func live(
        answer: @escaping @Sendable (Problem.Context) async -> Problem?,
        signIn: (@Sendable (Problem.Context) async -> Problem?)?
    ) -> Self {
        Self(
            path: { await LiveProbes.path() },
            resolve: { await LiveProbes.resolve($0, timeout: probeTimeout) },
            connect: { await LiveProbes.connect($0, $1, tls: false, timeout: probeTimeout) },
            tls: { await LiveProbes.connect($0, $1, tls: true, timeout: probeTimeout) },
            answer: answer,
            signIn: signIn
        )
    }
}

/// The system calls behind the live environment. Each finishes once, whichever comes first: the
/// answer, the timeout or cancellation.
enum LiveProbes {
    static func path() async -> ConnectionCheck.PathSnapshot {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "ConnectionCheck.path")
        let found = await withCheckedContinuation { (continuation: CheckedContinuation<ConnectionCheck.PathSnapshot, Never>) in
            let once = Once()
            monitor.pathUpdateHandler = { path in
                guard once.claim() else { return }
                continuation.resume(returning: LiveProbes.snapshot(of: path))
            }
            monitor.start(queue: queue)
        }
        monitor.cancel()
        return found
    }

    static func snapshot(of path: NWPath) -> ConnectionCheck.PathSnapshot {
        let vpnUp = TailscaleInterface.isUp()
        guard path.status != .satisfied else { return .init(status: .online, vpnUp: vpnUp) }
        let status: ConnectionCheck.PathSnapshot.Status = switch path.unsatisfiedReason {
        case .cellularDenied: .mobileDataOff
        case .wifiDenied: .wifiOff
        case .localNetworkDenied: .localNetworkDenied
        default: .offline
        }
        return .init(status: status, vpnUp: vpnUp)
    }

    /// `getaddrinfo` on a background queue: it blocks and can't be cancelled, so a timeout stops
    /// waiting for it rather than stopping it.
    static func resolve(_ host: String, timeout: Duration) async -> ConnectionCheck.Resolution {
        let once = Once()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ConnectionCheck.Resolution, Never>) in
                once.onCancel { continuation.resume(returning: .timedOut) }
                DispatchQueue.global(qos: .userInitiated).async {
                    let resolution = LiveProbes.addresses(of: host)
                    if once.claim() { continuation.resume(returning: resolution) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout.seconds) {
                    if once.claim() { continuation.resume(returning: .timedOut) }
                }
            }
        } onCancel: {
            once.cancel()
        }
    }

    static func addresses(of host: String) -> ConnectionCheck.Resolution {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0, let first = list else { return .notFound }
        defer { freeaddrinfo(list) }
        var found: [String] = []
        var entry: UnsafeMutablePointer<addrinfo>? = first
        while let current = entry {
            var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(current.pointee.ai_addr, current.pointee.ai_addrlen, &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0 {
                found.append(String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
            entry = current.pointee.ai_next
        }
        return found.isEmpty ? .notFound : .addresses(found)
    }

    /// A TCP connection, with TLS when asked, that is closed as soon as it's ready.
    static func connect(_ host: String, _ port: Int, tls: Bool, timeout: Duration) async -> HermesError.Reason? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return .cannotConnect }
        let parameters = tls ? NWParameters(tls: NWProtocolTLS.Options()) : NWParameters.tcp
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        let queue = DispatchQueue(label: "ConnectionCheck.connect")
        let once = Once()
        let found = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<HermesError.Reason?, Never>) in
                once.onCancel { continuation.resume(returning: .timedOut) }
                connection.stateUpdateHandler = { state in
                    let outcome: HermesError.Reason??
                    switch state {
                    case .ready: outcome = .some(nil)
                    case .waiting(let error), .failed(let error): outcome = .some(LiveProbes.reason(of: error))
                    default: outcome = .none
                    }
                    if let outcome, once.claim() { continuation.resume(returning: outcome) }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout.seconds) {
                    if once.claim() { continuation.resume(returning: .timedOut) }
                }
            }
        } onCancel: {
            once.cancel()
        }
        connection.cancel()
        return found
    }

    static func reason(of error: NWError) -> HermesError.Reason {
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED: return .cannotConnect
            case .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN: return .noRoute
            case .ETIMEDOUT: return .timedOut
            default: return .cannotConnect
            }
        case .dns: return .nameNotFound
        case .tls(let status): return HermesError.Certificate(status: status).map(HermesError.Reason.certificate) ?? .tls
        default: return .cannotConnect
        }
    }
}

/// Lets exactly one of several racing callbacks finish a continuation.
final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    private var cancelHandler: (() -> Void)?

    func claim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }

    /// Runs `handler` on `cancel()`, or at once when that already happened.
    func onCancel(_ handler: @escaping () -> Void) {
        let runNow: Bool = lock.withLock {
            guard !claimed else { return false }
            cancelHandler = handler
            return cancelled
        }
        if runNow, claim() { handler() }
    }

    private var cancelled = false

    func cancel() {
        let handler: (() -> Void)? = lock.withLock {
            cancelled = true
            return cancelHandler
        }
        if let handler, claim() { handler() }
    }
}

private extension Duration {
    var seconds: Double {
        let (whole, fraction) = components
        return Double(whole) + Double(fraction) / 1e18
    }
}

extension HermesError {
    /// App Transport Security refuses plain http to a name before looking it up, so a name that
    /// doesn't exist (a tailnet name with Tailscale or MagicDNS off) would read as needing HTTPS.
    /// This looks the name up, and one this device can't find becomes the failure to fix first
    /// (`docs/errors.md` §5 conn.insecure).
    public func checkingName() async -> HermesError {
        await checkingName { await LiveProbes.resolve($0, timeout: ConnectionCheck.Environment.probeTimeout) }
    }

    func checkingName(resolve: @Sendable (String) async -> ConnectionCheck.Resolution) async -> HermesError {
        guard case .unreachable(let host, .insecure) = self,
              await ConnectionCheck.cannotFind(host, resolve: resolve) else { return self }
        return .unreachable(host: host, reason: .nameNotFound)
    }
}
