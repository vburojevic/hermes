import Foundation
import Testing
@testable import HermesKit

@Suite("Pairing links")
struct PairingLinkTests {
    @Test func roundTripsAGatewayWithBotMode() throws {
        let link = PairingLink(
            name: "MacBook Pro",
            gateway: try #require(URL(string: "https://mac.tail0.ts.net:8642")),
            apiKey: "k3y+with&odd=chars/and spaces",
            backend: BackendLink(url: try #require(URL(string: "https://mac.tail0.ts.net")), signIn: .automatic)
        )
        let url = link.url
        // A universal link only Hermes opens; the details in the fragment, which no browser sends.
        #expect(url.scheme == "https" && url.host() == "hermesapp.dev" && url.path() == "/connect")
        #expect(url.query() == nil)
        #expect(url.fragment(percentEncoded: true)?.contains("key=") == true)
        #expect(PairingLink(url: url) == link)
        #expect(link.isReachableFromOtherDevices)
    }

    @Test func olderCodesStillConnect() {
        let old = URL(string: "hermesapp://connect?v=1&name=Home&gateway=http%3A%2F%2Fmac.local%3A8642&key=k%2B1")!
        #expect(PairingLink(url: old)?.apiKey == "k+1")
        #expect(PairingLink(url: URL(string: "https://evil.example/connect#v=1&gateway=mac.local:8642&key=k")!) == nil)
        #expect(PairingLink(url: URL(string: "https://hermesapp.dev/other#v=1&gateway=mac.local:8642&key=k")!) == nil)
    }

    @Test func carriesOnlyTheCredentialItsSignInNeeds() throws {
        let gateway = try #require(URL(string: "http://192.168.1.20:8642"))
        let backend = try #require(URL(string: "http://192.168.1.20:9119"))
        let token = PairingLink(name: "Home", gateway: gateway, apiKey: "k", backend: BackendLink(url: backend, signIn: .token), backendToken: "t0k")
        #expect(PairingLink(url: token.url)?.backendToken == "t0k")
        let password = PairingLink(
            name: "Home", gateway: gateway, apiKey: "k",
            backend: BackendLink(url: backend, signIn: .password, username: "admin"), backendToken: "ignored"
        )
        let decoded = try #require(PairingLink(url: password.url))
        #expect(decoded.backendToken == nil)
        #expect(decoded.backend?.username == "admin")
        #expect(!password.url.absoluteString.contains("ignored"))
    }

    @Test func rejectsForeignOrIncompleteLinks() {
        #expect(PairingLink(url: URL(string: "https://hermesapp.dev/connect?v=1&gateway=x&key=y")!) == nil)
        #expect(PairingLink(url: URL(string: "hermesapp://connect?v=1&gateway=mac.local:8642")!) == nil)
        #expect(PairingLink(url: URL(string: "hermesapp://connect?v=2&gateway=mac.local:8642&key=k")!) == nil)
        #expect(PairingLink(url: URL(string: "hermesapp-dev://connect?v=1&gateway=mac.local:8642&key=k")!)?.gateway.port == 8642)
    }

    @Test func loopbackAddressesCannotPairAnotherDevice() throws {
        let local = PairingLink(name: "This Mac", gateway: try #require(URL(string: "http://127.0.0.1:8642")), apiKey: "k")
        #expect(!local.isReachableFromOtherDevices)
        // A local-only Bot Mode backend doesn't block pairing: the code just leaves it out.
        let mixed = PairingLink(
            name: "Mixed", gateway: try #require(URL(string: "https://mac.tail0.ts.net:8642")), apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "http://localhost:9119")), signIn: .automatic)
        )
        #expect(mixed.isReachableFromOtherDevices)
        #expect(mixed.forOtherDevices.backend == nil)
        #expect(mixed.forOtherDevices.apiKey == "k")
        let shared = PairingLink(
            name: "Shared", gateway: try #require(URL(string: "https://mac.tail0.ts.net:8642")), apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "https://mac.tail0.ts.net")), signIn: .automatic)
        )
        #expect(shared.forOtherDevices == shared)
    }

    @Test func aLoopbackGatewayPairsAtThisMachinesTailnetAddress() throws {
        let local = PairingLink(
            name: "This Mac", gateway: try #require(URL(string: "http://127.0.0.1:8642")), apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "http://127.0.0.1:9119")), signIn: .automatic)
        )
        // The gateway moves; the backend stays behind unless it answers there too.
        let gatewayOnly = local.at(host: "100.101.102.103")
        #expect(gatewayOnly.gateway.absoluteString == "http://100.101.102.103:8642")
        #expect(gatewayOnly.isReachableFromOtherDevices)
        #expect(gatewayOnly.forOtherDevices.backend == nil)
        #expect(gatewayOnly.apiKey == "k" && gatewayOnly.name == "This Mac")
        let backendURL = try #require(URL(string: "http://100.101.102.103:9119"))
        let both = local.at(host: "100.101.102.103", backend: backendURL)
        #expect(both.forOtherDevices.backend?.url.absoluteString == "http://100.101.102.103:9119")
        #expect(PairingLink(url: both.url) == both)
        // An IPv6 tailnet address goes in brackets.
        let v6 = local.at(host: "fd7a:115c:a1e0::1")
        #expect(v6.gateway.absoluteString == "http://[fd7a:115c:a1e0::1]:8642")
        #expect(PairingLink(url: v6.url)?.gateway == v6.gateway)
    }

    @Test func aLoopbackGatewayPairsThroughTailscaleServeOverHTTPS() throws {
        let local = PairingLink(
            name: "This Mac", gateway: try #require(URL(string: "http://127.0.0.1:8642")), apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "http://127.0.0.1:9119")), signIn: .automatic)
        )
        // Serve answers at the Mac's tailnet name over https, on the gateway's own port.
        let served = local.at(host: "mac.tail0.ts.net", scheme: "https")
        #expect(served.gateway.absoluteString == "https://mac.tail0.ts.net:8642")
        #expect(served.isReachableFromOtherDevices)
        #expect(served.forOtherDevices.backend == nil)
        #expect(PairingLink(url: served.url)?.gateway == served.gateway)
    }

    @Test func botModeServedAtTheTailnetNamesRootTravelsWithTheSessionToken() throws {
        let local = PairingLink(
            name: "This Mac", gateway: try #require(URL(string: "http://127.0.0.1:8642")), apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "http://127.0.0.1:9119")), signIn: .automatic)
        )
        let root = try #require(PairingLink.httpsRoot(at: "mac.tail0.ts.net"))
        #expect(root.absoluteString == "https://mac.tail0.ts.net")
        // Hermes 1.0 keeps the token out of its start page, so the automatic sign-in travels as
        // the token the backend has now.
        let paired = local.at(host: "mac.tail0.ts.net", scheme: "https", backend: root, sessionToken: "tok-now")
        let other = try #require(PairingLink(url: paired.forOtherDevices.url))
        #expect(other.gateway.absoluteString == "https://mac.tail0.ts.net:8642")
        #expect(other.backend == BackendLink(url: root, signIn: .token))
        #expect(other.backendToken == "tok-now")
        // Without a token (an older Hermes puts it in the page) the sign-in stays automatic.
        let older = local.at(host: "mac.tail0.ts.net", scheme: "https", backend: root)
        #expect(older.backend == BackendLink(url: root, signIn: .automatic))
        #expect(older.backendToken == nil)
        // A token sign-in switched onto a Tailscale Serve root adopts the verified served token
        // instead of carrying a stale token from a different local port.
        let tokenMode = PairingLink(
            name: "This Mac", gateway: local.gateway, apiKey: "k",
            backend: BackendLink(url: URL(string: "http://127.0.0.1:9119")!, signIn: .token),
            backendToken: "stale-9119-tok"
        ).at(host: "mac.tail0.ts.net", scheme: "https", backend: root, sessionToken: "verified-9120-tok")
        #expect(tokenMode.backend == BackendLink(url: root, signIn: .token))
        #expect(tokenMode.backendToken == "verified-9120-tok")
        // A password sign-in never turns into a token.
        let gated = PairingLink(
            name: "This Mac", gateway: local.gateway, apiKey: "k",
            backend: BackendLink(url: try #require(URL(string: "http://127.0.0.1:9119")), signIn: .password, username: "admin")
        ).at(host: "mac.tail0.ts.net", scheme: "https", backend: root, sessionToken: "tok-now")
        #expect(gated.backend == BackendLink(url: root, signIn: .password, username: "admin"))
        #expect(gated.backendToken == nil)
    }
}
