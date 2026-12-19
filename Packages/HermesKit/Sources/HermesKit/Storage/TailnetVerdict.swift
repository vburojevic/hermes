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
}
