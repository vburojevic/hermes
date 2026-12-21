import Foundation
import HermesKit
import Synchronization

/// Whether another device can reach a gateway on this Mac's loopback address over Tailscale
/// (`docs/connecting-and-voice.md` §2.1): Tailscale Serve at this Mac's tailnet name, the gateway
/// at its tailnet address, or neither. Hermes binds 127.0.0.1 unless told otherwise, so often
/// it's neither.
enum TailnetReach: Equatable, Sendable {
    /// Tailscale is off on this Mac: no tunnel holds a tailnet address.
    case noTailscale
    /// The gateway answers at this Mac's tailnet `address`, and its Bot Mode backend at `backend`
    /// when another device reaches that too. `secure` when it's Tailscale Serve: https at the Mac's
    /// tailnet name.
    case reachable(address: String, secure: Bool, backend: URL?)
    /// Tailscale is up at `address`, but the gateway only listens on this Mac's loopback address.
    case listensLocally(address: String)
    /// Tailscale is up at `address`, but the gateway doesn't answer on this Mac either: it isn't
    /// running, or it's still starting. `behindServe` when Tailscale Serve shares its port, so it
    /// has to listen on loopback (a 0.0.0.0 bind collides with Serve there).
    case notAnswering(address: String, behindServe: Bool)

    /// Asks the gateway's unauthenticated `GET /v1/health` (and the backend's `GET /api/status`)
    /// over https at this Mac's tailnet name (Tailscale Serve), over http at its tailnet address,
    /// and on loopback, all at once, so the slowest check sets the wait rather than their sum.
    /// Behind Serve the backend may answer on its own port or at the name's https root.
    static func check(gateway: URL, backend: URL?) async -> TailnetReach {
        guard let address = ownAddress else { return .noTailscale }
        async let loopback = status(of: gateway.appending(path: "v1/health"))
        async let atAddress = status(of: PairingLink.url(gateway, at: address).appending(path: "v1/health"))
        let name = await tailnetName(of: address)
        var atName: Int?
        if let name {
            atName = await status(of: PairingLink.url(gateway, at: name, scheme: "https").appending(path: "v1/health"))
        }
        switch TailnetVerdict.of(serve: atName, address: await atAddress, loopback: await loopback) {
        case .serve:
            guard let name else { return .listensLocally(address: address) }
            guard let backend, let root = PairingLink.httpsRoot(at: name) else {
                return .reachable(address: name, secure: true, backend: nil)
            }
            let ownPort = PairingLink.url(backend, at: name, scheme: "https")
            async let atOwnPort = status(of: ownPort.appending(path: "api/status"))
            async let atRoot = backendStatus(of: root.appending(path: "api/status"))
            async let local = backendStatus(of: backend.appending(path: "api/status"))
            let rootAnswer = await atRoot
            let place = TailnetVerdict.servedBackend(
                ownPort: await atOwnPort, root: rootAnswer.status, rootVersion: rootAnswer.version, localVersion: await local.version
            )
            return .reachable(address: name, secure: true, backend: place.map { $0 == .ownPort ? ownPort : root })
        case .address:
            let url = backend.map { PairingLink.url($0, at: address) }
            let answers = await url.asyncMap { await status(of: $0.appending(path: "api/status")) }
            return .reachable(address: address, secure: false, backend: TailnetVerdict.backendAnswers(answers ?? nil) ? url : nil)
        case .listensLocally:
            return .listensLocally(address: address)
        case .notAnswering(let behindServe):
            return .notAnswering(address: address, behindServe: behindServe)
        }
    }

    /// This Mac's tailnet address. `-HERMES_TAILNET_ADDRESS <address>|none` (Debug) stands in for
    /// it, so each state can be shown whatever Tailscale is doing.
    private static var ownAddress: String? {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "HERMES_TAILNET_ADDRESS") {
            return value == "none" ? nil : value
        }
        #endif
        return TailscaleInterface.ownAddress()
    }

    /// This Mac's MagicDNS name ("mac.tailnet.ts.net"), from the tailnet address's reverse lookup,
    /// within 3 s. `-HERMES_TAILNET_NAME <name>|none` (Debug) stands in for it.
    private static func tailnetName(of address: String) async -> String? {
        #if DEBUG
        if let value = UserDefaults.standard.string(forKey: "HERMES_TAILNET_NAME") {
            return value == "none" ? nil : value
        }
        #endif
        // A lookup can't be cancelled, and without MagicDNS it goes to the network's resolver,
        // which may stall. So it isn't awaited: whichever of it and a 3 s timer ends first answers,
        // and a late lookup finishes on its own. (A task group would wait for it all the same.)
        return await withCheckedContinuation { continuation in
            let answer = FirstAnswer(continuation)
            Task.detached(priority: .userInitiated) { answer.resume(confirmedName(of: address)) }
            Task.detached { try? await Task.sleep(for: .seconds(3)); answer.resume(nil) }
        }
    }

    /// The `.ts.net` name the address's reverse lookup gives, kept only when that name resolves
    /// back to the address: a resolver other than Tailscale's could name any host, and the code
    /// would send the API key there.
    nonisolated private static func confirmedName(of address: String) -> String? {
        guard let name = reverseLookup(address), name.hasSuffix(".ts.net"),
              addresses(of: name).contains(address) else { return nil }
        return name
    }

    nonisolated private static func reverseLookup(_ address: String) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(address, nil, &hints, &info) == 0, let first = info else { return nil }
        defer { freeaddrinfo(info) }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(first.pointee.ai_addr, first.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NAMEREQD) == 0 else {
            return nil
        }
        return host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            .trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
    }

    /// The numeric addresses `name` resolves to.
    nonisolated private static func addresses(of name: String) -> Set<String> {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(name, nil, &hints, &info) == 0 else { return [] }
        defer { freeaddrinfo(info) }
        var found = Set<String>()
        var next = info
        while let entry = next {
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found.insert(host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            }
            next = entry.pointee.ai_next
        }
        return found
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // A busy Mac (a build, `hermes update`) answers its own health check in seconds, not
        // milliseconds; a shorter wait read a slow gateway as one that isn't there.
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 8
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    private static func status(of url: URL) async -> Int? {
        guard let (_, response) = try? await session.data(from: url) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }

    /// A backend's `GET /api/status`: the HTTP status, and Hermes's version from a 2xx answer.
    private static func backendStatus(of url: URL) async -> (status: Int?, version: String?) {
        guard let (data, response) = try? await session.data(from: url) else { return (nil, nil) }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard let status, (200..<300).contains(status) else { return (status, nil) }
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (status, json?["version"] as? String)
    }

    /// Finds a local session token that `backendURL` actually accepts (`GET /api/sessions?limit=1`
    /// with `X-Hermes-Session-Token` -> 2xx), so a pairing code never carries a different local
    /// port's ephemeral token when Tailscale Serve fronts Hermes 1.0's persistent Webapp listener.
    static func verifiedSessionToken(
        for backendURL: URL,
        localBackend: URL?,
        savedToken: String? = nil
    ) async -> String? {
        let localToken = localBackend.flatMap { BackendClient.defaultLocalTokenProvider?($0) }
        #if os(macOS)
        let webappToken = LocalRendezvousToken.readWebappToken()
        #else
        let webappToken: String? = nil
        #endif
        let candidates = TailnetVerdict.sessionTokenCandidates(
            backendURL: backendURL,
            localToken: localToken,
            webappToken: webappToken,
            savedToken: savedToken
        )
        for token in candidates {
            if await acceptsSessionToken(token, at: backendURL) {
                return token
            }
        }
        return nil
    }

    private static func acceptsSessionToken(_ token: String, at backendURL: URL) async -> Bool {
        var components = URLComponents(url: backendURL.appending(path: "api/sessions"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "limit", value: "1")]
        guard let url = components?.url else { return false }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Hermes-Session-Token")
        guard let (_, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return false }
        return (200..<300).contains(http.statusCode)
    }
}

/// Resumes a continuation with the first answer it's given and drops the rest.
private nonisolated final class FirstAnswer: Sendable {
    private let continuation: Mutex<CheckedContinuation<String?, Never>?>

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = Mutex(continuation)
    }

    func resume(_ value: String?) {
        continuation.withLock { pending in
            pending?.resume(returning: value)
            pending = nil
        }
    }
}

private extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async -> T) async -> T? {
        guard let self else { return nil }
        return await transform(self)
    }
}
