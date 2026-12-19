import Foundation
import HermesKit

/// Whether another device can reach a gateway on this Mac's loopback address over Tailscale
/// (`docs/connecting-and-voice.md` §2.1): this Mac's tailnet address, and whether Hermes answers
/// there. Hermes binds 127.0.0.1 unless API_SERVER_HOST says otherwise, so often it doesn't.
enum TailnetReach: Equatable, Sendable {
    /// Tailscale is off on this Mac: no tunnel holds a tailnet address.
    case noTailscale
    /// The gateway answers at this Mac's tailnet `address`; its Bot Mode backend too when `backend`.
    case reachable(address: String, backend: Bool)
    /// Tailscale is up at `address`, but the gateway only listens on this Mac's loopback address.
    case listensLocally(address: String)

    /// Asks the gateway's unauthenticated `GET /v1/health` (and the backend's `GET /api/status`)
    /// at this Mac's tailnet address, the way the welcome window finds Hermes on loopback.
    static func check(gateway: URL, backend: URL?) async -> TailnetReach {
        guard let address = ownAddress else { return .noTailscale }
        let health = PairingLink.url(gateway, at: address).appending(path: "v1/health")
        guard let code = await status(of: health), (200..<300).contains(code) else {
            return .listensLocally(address: address)
        }
        var backendAnswers = false
        if let backend, let code = await status(of: PairingLink.url(backend, at: address).appending(path: "api/status")) {
            backendAnswers = code < 500
        }
        return .reachable(address: address, backend: backendAnswers)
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

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 2.5
        configuration.timeoutIntervalForResource = 4
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    private static func status(of url: URL) async -> Int? {
        guard let (_, response) = try? await session.data(from: url) else { return nil }
        return (response as? HTTPURLResponse)?.statusCode
    }
}
