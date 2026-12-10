import Foundation
import Testing
@testable import HermesKit

/// What a Bot Mode socket says when the system cuts it under a request (`docs/errors.md` §7.2):
/// never an error the app has no explanation for, and the §5 rows with their checks when the
/// system says the backend can't be reached.
@Suite("Bot Mode socket closes")
struct GatewaySocketTests {
    private static let home = Problem.Context(place: .backend, host: "192.168.1.20", port: 9119, name: "Studio", device: .iphone)
    private static let tailnet = Problem.Context(place: .backend, host: "studio.tail1234.ts.net", port: 9119, name: "Studio", device: .iphone)

    private static func posix(_ code: Int32) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

    @Test func noRouteReadsAsUnreachableWithTailscaleOnATailnet() {
        for code in [ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH] {
            let error = GatewaySocket.dropped(Self.posix(code), host: "studio.tail1234.ts.net")
            #expect(error as? HermesError == .unreachable(host: "studio.tail1234.ts.net", reason: .noRoute))
        }
        let error = GatewaySocket.dropped(Self.posix(EHOSTUNREACH), host: "studio.tail1234.ts.net")
        let problem = Problem.of(error, in: Self.tailnet)
        #expect(problem.id == "conn.unreachableHost")
        #expect(problem.cause == "Tailscale is off on this iPhone, or the computer running Hermes is offline in Tailscale.")
        #expect(problem.actions.contains(.checkAgain))
    }

    @Test func aRefusedOrSilentBackendReadsAsItsRow() {
        let refused = Problem.of(GatewaySocket.dropped(Self.posix(ECONNREFUSED), host: "192.168.1.20"), in: Self.home)
        #expect(refused.id == "conn.refused")
        #expect(refused.cause == "The computer was found, but nothing accepted the connection on port 9119.")

        let silent = Problem.of(GatewaySocket.dropped(Self.posix(ETIMEDOUT), host: "192.168.1.20"), in: Self.home)
        #expect(silent.id == "conn.timeout")
        #expect(silent.cause == "The computer may be asleep, or a firewall is dropping the connection.")
    }

    /// Network.framework's own POSIX domain, which a WebSocket task can pass up unchanged, reads
    /// the same as Foundation's.
    @Test func networkFrameworkSocketErrorsReadTheSame() {
        let refused = GatewaySocket.dropped(NSError(domain: "kNWErrorDomainPOSIX", code: Int(ECONNREFUSED)), host: "192.168.1.20")
        #expect(refused as? HermesError == .unreachable(host: "192.168.1.20", reason: .cannotConnect))
        #expect(Problem.of(refused, in: Self.home).id == "conn.refused")
        let noRoute = GatewaySocket.dropped(NSError(domain: "kNWErrorDomainPOSIX", code: Int(EHOSTUNREACH)), host: "192.168.1.20")
        #expect(noRoute as? HermesError == .unreachable(host: "192.168.1.20", reason: .noRoute))
    }

    /// A link that was up and dropped (reset, not connected, broken pipe) is the socket's own
    /// "lost the connection", typed, so `Problem` reads the drop.
    @Test func aDroppedLinkIsTheSocketsOwnLoss() {
        for code in [ECONNRESET, ENOTCONN, EPIPE, ECONNABORTED] {
            let error = GatewaySocket.dropped(Self.posix(code), host: "192.168.1.20")
            #expect((error as? GatewaySocket.Failure)?.closeKind == .lost)
        }
        let other = GatewaySocket.dropped(NSError(domain: "kNWErrorDomainPOSIX", code: 100), host: "192.168.1.20")
        #expect((other as? GatewaySocket.Failure)?.closeKind == .lost)
    }

    @Test func errorsThatAlreadySayWhyPassThrough() {
        let url = URLError(.networkConnectionLost)
        #expect((GatewaySocket.dropped(url, host: "h") as? URLError)?.code == .networkConnectionLost)
        let refusal = GatewaySocket.Failure.signInRefused("h")
        #expect(GatewaySocket.dropped(refusal, host: "h") as? GatewaySocket.Failure == refusal)
        let unreachable = HermesError.unreachable(host: "h", reason: .offline)
        #expect(GatewaySocket.dropped(unreachable, host: "h") as? HermesError == unreachable)
    }

    /// A checkpoint restore or a Passwords unlock cut off under the socket gives the §5 reason as
    /// its short cause, never "no explanation yet".
    @Test func anAreaChangeCutOffNamesTheReason() {
        let unreachable = GatewaySocket.dropped(Self.posix(EHOSTUNREACH), host: "studio.tail1234.ts.net")
        let cause = Problem.changeCause(unreachable, in: Self.tailnet)
        #expect(cause == "Tailscale is off on this iPhone, or the computer running Hermes is offline in Tailscale.")

        let dropped = GatewaySocket.dropped(Self.posix(ECONNRESET), host: "192.168.1.20")
        #expect(Problem.changeCause(dropped, in: Self.home) == "The connection to Studio dropped. Reconnecting…")
        #expect(!Problem.changeCause(dropped, in: Self.home).contains("no explanation"))
    }
}
