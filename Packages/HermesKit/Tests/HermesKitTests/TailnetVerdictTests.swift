import Testing
@testable import HermesKit

@Suite("Pair a Device over Tailscale")
struct TailnetVerdictTests {
    @Test func tailscaleServeWinsOverTheAddress() {
        #expect(TailnetVerdict.of(serve: 200, address: 200, loopback: 200) == .serve)
        #expect(TailnetVerdict.of(serve: nil, address: 200, loopback: 200) == .address)
    }

    @Test func aGatewayOnLoopbackOnlyListensLocally() {
        #expect(TailnetVerdict.of(serve: nil, address: nil, loopback: 200) == .listensLocally)
        // No tailnet name: the https check never ran.
        #expect(TailnetVerdict.of(serve: nil, address: nil, loopback: 204) == .listensLocally)
    }

    @Test func serveWithNothingBehindItIsAGatewayThatCantBind() {
        // Serve holds the port on the tailnet address; a gateway set to 0.0.0.0 there fails to
        // bind and nothing answers, so Serve answers 502.
        #expect(TailnetVerdict.of(serve: 502, address: nil, loopback: nil) == .notAnswering(behindServe: true))
        #expect(TailnetVerdict.of(serve: nil, address: nil, loopback: nil) == .notAnswering(behindServe: false))
    }

    @Test func aBackendCountsOnlyWhenItTakesTheRequest() {
        #expect(TailnetVerdict.backendAnswers(200))
        #expect(TailnetVerdict.backendAnswers(401))
        // hermes serve refuses a Host header that isn't its own.
        #expect(!TailnetVerdict.backendAnswers(400))
        #expect(!TailnetVerdict.backendAnswers(502))
        #expect(!TailnetVerdict.backendAnswers(nil))
    }

    @Test func aBackendSharedAtTheServeRootCountsOnlyWhenItIsThisMacsHermes() {
        // Its own port wins whenever Hermes answers there.
        #expect(TailnetVerdict.servedBackend(ownPort: 200, root: 200, rootVersion: "1.0.7", localVersion: "1.0.7") == .ownPort)
        #expect(TailnetVerdict.servedBackend(ownPort: 401, root: nil, rootVersion: nil, localVersion: "1.0.7") == .ownPort)
        // The root: a backend's status with this Mac's version. Another Hermes of that version passes
        // too; its backend then refuses the token, and Bot Mode says so.
        #expect(TailnetVerdict.servedBackend(ownPort: nil, root: 200, rootVersion: "1.0.7", localVersion: "1.0.7") == .servedRoot)
        // Something else Serve shares there, a Hermes of another version, or no local answer to compare with.
        #expect(TailnetVerdict.servedBackend(ownPort: nil, root: 200, rootVersion: nil, localVersion: "1.0.7") == nil)
        #expect(TailnetVerdict.servedBackend(ownPort: nil, root: 200, rootVersion: "0.23.1", localVersion: "1.0.7") == nil)
        #expect(TailnetVerdict.servedBackend(ownPort: nil, root: 200, rootVersion: "1.0.7", localVersion: nil) == nil)
        #expect(TailnetVerdict.servedBackend(ownPort: 400, root: 401, rootVersion: nil, localVersion: "1.0.7") == nil)
    }
}
