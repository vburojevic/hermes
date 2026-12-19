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
}
