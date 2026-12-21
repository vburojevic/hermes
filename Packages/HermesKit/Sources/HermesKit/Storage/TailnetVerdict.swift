import Foundation

/// What Pair a Device makes of a loopback gateway's health checks over Tailscale
/// (`docs/connecting-and-voice.md` §2.1). Each status is the HTTP status that came back, or nil when
/// nothing answered (refused, timed out, a TLS failure).
public enum TailnetVerdict: Equatable, Sendable {
    /// Tailscale Serve answers at the Mac's tailnet name: pair over https there.
    case serve
    /// The gateway answers at the tailnet address itself (it binds every network).
    case address
    /// It answers on loopback only.
    case listensLocally
    /// Nothing answers on loopback either. `behindServe` when Serve answered for the port all the
    /// same (a 502 with nothing behind it): Serve is set up, and a gateway that tries to bind
    /// 0.0.0.0 on that port can't, so it has to listen on loopback again.
    case notAnswering(behindServe: Bool)

    /// `serve` is the https check at the tailnet name (nil when there's no name), `address` the
    /// http check at the tailnet address, `loopback` the check on this Mac.
    public static func of(serve: Int?, address: Int?, loopback: Int?) -> TailnetVerdict {
        if let serve, (200..<300).contains(serve) { return .serve }
        if let address, (200..<300).contains(address) { return .address }
        if let loopback, (200..<300).contains(loopback) { return .listensLocally }
        return .notAnswering(behindServe: serve != nil)
    }

    /// Whether a Bot Mode backend's `GET /api/status` answer means it can be paired: it answered
    /// and isn't refusing the request itself. A loopback `hermes serve` answers 400 to a Host header
    /// that isn't its own, which Serve can forward.
    public static func backendAnswers(_ status: Int?) -> Bool {
        guard let status else { return false }
        return (200..<300).contains(status) || status == 401
    }

    /// Where Tailscale Serve shares a Bot Mode backend at the Mac's tailnet name.
    public enum BackendPlace: Equatable, Sendable {
        /// On the backend's own port (`tailscale serve --https=9119 …`).
        case ownPort
        /// At the name's https root (`https://mac.tailnet.ts.net`), where people often share the
        /// dashboard, behind a proxy that gives `hermes serve` its own Host header.
        case servedRoot
    }

    /// Which of the two Serve checks of a backend another device can pair Bot Mode at. On its own
    /// port any answer from Hermes will do (`backendAnswers`). The root can be anything Serve
    /// shares there, so it counts only as a backend's `GET /api/status` with the same `version` as
    /// the backend on this Mac.
    public static func servedBackend(ownPort: Int?, root: Int?, rootVersion: String?, localVersion: String?) -> BackendPlace? {
        if backendAnswers(ownPort) { return .ownPort }
        if let root, (200..<300).contains(root), let localVersion, rootVersion == localVersion { return .servedRoot }
        return nil
    }

    /// Ordered, deduplicated local session token candidates to test against a Tailscale-served
    /// backend before putting a token into a pairing code (`docs/connecting-and-voice.md` §2.1).
    ///
    /// Tailscale Serve's https root (`port == nil`) commonly fronts Hermes 1.0's persistent Webapp
    /// listener (`webapp/session-token`, port 9120), whereas an explicit port (`:9119`) commonly
    /// fronts standalone `hermes serve` (`host-serve.token`). Trying the matching candidate first
    /// avoids embedding a different local port's ephemeral token.
    public static func sessionTokenCandidates(
        backendURL: URL,
        localToken: String?,
        webappToken: String?,
        savedToken: String?
    ) -> [String] {
        let raw: [String?] = backendURL.port == nil
            ? [webappToken, localToken, savedToken]
            : [localToken, savedToken, webappToken]
        var seen = Set<String>()
        var result: [String] = []
        for candidate in raw {
            guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }
}
