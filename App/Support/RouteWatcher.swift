import Foundation
import HermesKit
import Network

/// The device's route to the network: up or down (and why, when a setting is in the way), and
/// a change worth acting on, reported once a handover has settled.
@MainActor
final class RouteWatcher {
    /// There's no route because of a setting, not for want of a network.
    nonisolated enum Blocked: Equatable, Sendable {
        /// Mobile Data is off for this app (Settings → Hermes), and there's no Wi-Fi.
        case mobileDataOff
        /// Wi-Fi is off for this app (WLAN & Mobile Data, on some devices).
        case wifiOff

        var reason: HermesError.Reason {
            switch self {
            case .mobileDataOff: .mobileDataOff
            case .wifiOff: .wifiOff
            }
        }
    }

    /// There is a route, or one that comes up when used (an on-demand VPN, cellular that
    /// activates on demand): only `unsatisfied` is down.
    private(set) var isUp = true
    private(set) var blocked: Blocked?
    /// A VPN tunnel (Tailscale's `utun`) is up: a name that doesn't resolve then means MagicDNS
    /// isn't answering, not that Tailscale is off (`docs/errors.md` §5 `chk.tailscale`).
    private(set) var vpnUp = false
    private var signature: String?
    private var settle: Task<Void, Never>?
    private var isCancelled = false
    private let onChange: @MainActor (_ cameBack: Bool) -> Void

    /// - Parameter onChange: the route changed (`cameBack`: after there was none), 1.5 s after the
    ///   last report of a handover, which reports several states in a row.
    init(onChange: @escaping @MainActor (_ cameBack: Bool) -> Void) {
        self.onChange = onChange
        RouteMonitor.shared.add(self)
    }

    func cancel() {
        isCancelled = true
        settle?.cancel()
        RouteMonitor.shared.remove(self)
    }

    fileprivate func receive(_ report: RouteMonitor.Report) {
        guard !isCancelled else { return }
        update(report.signature, isUp: report.isUp, vpnUp: report.vpnUp, blocked: report.blocked)
    }

    private func update(_ new: String, isUp: Bool, vpnUp: Bool, blocked: Blocked?) {
        if blocked != self.blocked { self.blocked = blocked }
        self.isUp = isUp
        self.vpnUp = vpnUp
        guard new != signature else { return }
        let previous = signature
        signature = new
        // The first report is no change; a route going away has nothing to reconnect over (and
        // a change it interrupted is moot).
        if new == "down" { settle?.cancel() }
        guard let previous, new != "down" else { return }
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.onChange(previous == "down")
        }
    }
}

/// The one path monitor behind every `RouteWatcher`: each gateway, its roster and the pairing
/// and editor screens used to run their own, and each report then read every interface's
/// addresses again (`TailscaleInterface`). It runs while any watcher does.
@MainActor
private final class RouteMonitor {
    static let shared = RouteMonitor()

    struct Report: Sendable {
        let signature: String
        let isUp: Bool
        let vpnUp: Bool
        let blocked: RouteWatcher.Blocked?
    }

    private struct Weak {
        weak var watcher: RouteWatcher?
    }

    private var watchers: [ObjectIdentifier: Weak] = [:]
    private var monitor: NWPathMonitor?
    private var last: Report?

    func add(_ watcher: RouteWatcher) {
        watchers[ObjectIdentifier(watcher)] = Weak(watcher: watcher)
        // A watcher that joins later starts from the route as it is, as its first report.
        if let last { watcher.receive(last) }
        start()
    }

    func remove(_ watcher: RouteWatcher) {
        watchers[ObjectIdentifier(watcher)] = nil
        watchers = watchers.filter { $0.value.watcher != nil }
        if watchers.isEmpty { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { path in
            let report = Self.report(path)
            Task { @MainActor in RouteMonitor.shared.deliver(report) }
        }
        monitor.start(queue: DispatchQueue(label: "hermes.network", qos: .utility))
        self.monitor = monitor
    }

    private func deliver(_ report: Report) {
        guard monitor != nil else { return }
        last = report
        watchers = watchers.filter { $0.value.watcher != nil }
        // Every watcher went away without `cancel` (a screen that closed): nothing listens.
        guard !watchers.isEmpty else {
            stop()
            return
        }
        for entry in watchers.values { entry.watcher?.receive(report) }
    }

    private func stop() {
        monitor?.cancel()
        monitor = nil
        last = nil
    }

    /// Only what changes the route: up or down, and which kinds of link carry it. iOS reports VPN
    /// tunnels (Tailscale, iCloud Private Relay) and interface reshuffles all the time; counting
    /// those as changes restarted connects until none could finish.
    nonisolated private static func report(_ path: NWPath) -> Report {
        let kinds = [NWInterface.InterfaceType.wifi, .cellular, .wiredEthernet].filter { path.usesInterfaceType($0) }
        let signature = path.status == .satisfied ? "up:" + kinds.map { "\($0)" }.joined(separator: ",") : "down"
        let blocked: RouteWatcher.Blocked? = switch path.status == .satisfied ? nil : path.unsatisfiedReason {
        case .cellularDenied?: .mobileDataOff
        case .wifiDenied?: .wifiOff
        default: nil
        }
        // A tunnel alone isn't Tailscale: a Mac always has a few `utun`s. Only one holding a
        // tailnet address counts (`TailscaleInterface`).
        return Report(signature: signature, isUp: path.status != .unsatisfied, vpnUp: TailscaleInterface.isUp(), blocked: blocked)
    }
}

/// Local network privacy (TN3179): a gateway at a local address needs the person's permission,
/// and a denial looks like any unreachable host. A connection that waits with
/// `localNetworkDenied` tells them apart.
nonisolated enum LocalNetworkAccess {
    /// Whether this device is refused local network access to `url`'s host. False for hosts that
    /// aren't on a local network, and when it can't tell within a moment.
    static func isDenied(for url: URL) async -> Bool {
        guard let host = url.host(), HermesError.isLocalNetwork(host) else { return false }
        let port = UInt16(exactly: url.port ?? (url.scheme == "https" ? 443 : 80)).flatMap(NWEndpoint.Port.init(rawValue:)) ?? .http
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let denied = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let once = Once(continuation)
            connection.stateUpdateHandler = { [weak connection] state in
                switch state {
                case .waiting:
                    once.resume(connection?.currentPath?.unsatisfiedReason == .localNetworkDenied)
                case .ready, .failed, .cancelled:
                    once.resume(false)
                default:
                    break
                }
            }
            connection.start(queue: DispatchQueue(label: "hermes.local-network-check", qos: .utility))
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) { once.resume(false) }
        }
        connection.cancel()
        return denied
    }

    /// A failure to reach `url`, with the cause only this device knows: a gateway at a local
    /// address that Local Network is off for reads as `localNetworkDenied`, not as a host that
    /// can't be reached (`docs/errors.md` §5, `conn.localNetwork`). Anything else comes back as it was.
    static func explaining(_ error: any Error, reaching url: URL) async -> any Error {
        let failure = (error as? URLError).map { HermesError.from(urlError: $0, host: url.host() ?? "") } ?? error as? HermesError
        guard case .unreachable(let host, let reason)? = failure else { return error }
        switch reason {
        case .offline, .cannotConnect, .noRoute, .nameNotFound, .timedOut, .other:
            return await isDenied(for: url) ? HermesError.unreachable(host: host, reason: .localNetworkDenied) : error
        default:
            return error
        }
    }

    nonisolated private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        init(_ continuation: CheckedContinuation<Bool, Never>) {
            self.continuation = continuation
        }

        func resume(_ value: Bool) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}
