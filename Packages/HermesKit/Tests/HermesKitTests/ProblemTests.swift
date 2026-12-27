import Foundation
import Testing
@testable import HermesKit

/// Every failure the app meets maps to one row of the error catalog, in its words
/// (`docs/errors.md`). The strings here are copied from the catalog, so a drift on either side
/// fails a test.
@Suite("Problems from errors")
struct ProblemTests {
    private static let gateway = Problem.Context(host: "mac-studio.local", port: 8642, name: "Studio", device: .iphone)
    private static let backend = Problem.Context(place: .backend, host: "mac-studio.local", port: 9119, device: .iphone)

    private static func gatewayProblem(_ error: any Error) -> Problem { Problem.of(error, in: gateway) }
    private static func backendProblem(_ error: any Error) -> Problem { Problem.of(error, in: backend) }

    // MARK: Connection (§5.2)

    @Test func offlineIsAWarningThatReconnectsByItself() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "mac-studio.local", reason: .offline))
        #expect(problem.id == "conn.offline")
        #expect(problem.family == .connection)
        #expect(problem.tone == .warning)
        #expect(problem.headline == "This iPhone is offline")
        #expect(problem.fix == ["Connect to Wi-Fi or Mobile Data. Hermes connects again by itself."])
        #expect(problem.section == "§5.2")
        #expect(problem.detail == Problem.Detail(domain: NSURLErrorDomain, code: URLError.notConnectedToInternet.rawValue))
    }

    @Test func deviceSettingsOpenTheirPage() {
        let mobile = Self.gatewayProblem(HermesError.unreachable(host: "h", reason: .mobileDataOff))
        #expect(mobile.id == "conn.mobileData")
        #expect(mobile.headline == "Mobile Data is off for Hermes")
        #expect(mobile.actions == [.openSettings(.mobileData), .checkAgain])
        #expect(mobile.status == "Mobile Data off")

        let wifi = Self.gatewayProblem(HermesError.unreachable(host: "h", reason: .wifiOff))
        #expect(wifi.headline == "Wi-Fi is off for Hermes")
        #expect(wifi.actions == [.openSettings(.wifi), .checkAgain])

        let local = Self.gatewayProblem(HermesError.unreachable(host: "h", reason: .localNetworkDenied))
        #expect(local.headline == "Hermes can't use your local network")
        #expect(local.cause == "Local Network is off for Hermes, and mac-studio.local is on the local network.")
        #expect(local.fix == ["In Settings → Apps → Hermes, turn on Local Network."])

        var mac = Self.gateway
        mac.device = .mac
        #expect(Problem.of(HermesError.unreachable(host: "h", reason: .localNetworkDenied), in: mac).fix
            == ["In System Settings → Privacy & Security → Local Network, turn on Hermes."])
    }

    @Test func aNameNotFoundIsATypoOrAnotherNetwork() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "mac-studio.local", reason: .nameNotFound))
        #expect(problem.id == "conn.dns")
        #expect(problem.headline == "Can't find mac-studio.local")
        #expect(problem.cause == "No server by that name answered. The address may have a typo, or the name only works on another network.")
        #expect(problem.fix == ["Check the address in Edit Gateway. For a `.local` or home-network name, use the computer's IP address."])
        #expect(problem.actions == [.checkAgain, .editGateway, .copyDetails])
        #expect(problem.detail?.code == URLError.cannotFindHost.rawValue)
    }

    @Test func aBannerSaysWhatTheCardSaysInTheSameContext() {
        var context = Problem.Context(host: "studio.tail1234.ts.net", port: 8642, device: .mac)
        context.vpnUp = true
        let error = HermesError.unreachable(host: "studio.tail1234.ts.net", reason: .nameNotFound)
        let card = Problem.of(error, in: context)
        let banner = error.recoverySuggestion(in: context)
        #expect(banner?.hasPrefix("MagicDNS isn't answering on this Mac.") == true)
        #expect(banner == ([card.cause].compactMap { $0 } + card.fix).joined(separator: " "))
    }

    @Test func aTailnetNameNotFoundGivesTheMagicDNSFix() {
        var context = Problem.Context(host: "studio.tail1234.ts.net", port: 8642, device: .iphone)
        let off = Problem.of(HermesError.unreachable(host: "", reason: .nameNotFound), in: context)
        #expect(off.cause == "This iPhone couldn't look up studio.tail1234.ts.net. Tailscale is off on this iPhone, or MagicDNS is off.")
        #expect(off.fix == ["Open Tailscale and turn it on. If it's on, turn on Use Tailscale DNS in its settings, or use the gateway's 100.x address in Edit Gateway."])

        context.vpnUp = true
        #expect(Problem.of(HermesError.unreachable(host: "", reason: .nameNotFound), in: context).cause
            == "MagicDNS isn't answering on this iPhone.")

        let short = Problem.Context(host: "mac-studio", port: 8642, device: .iphone)
        let shortFix = Problem.of(HermesError.unreachable(host: "", reason: .nameNotFound), in: short).fix.first ?? ""
        #expect(shortFix.hasPrefix("Open Tailscale"))
    }

    @Test func aRefusedConnectionNamesThePortAndGivesTheGatewayFix() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "mac-studio.local", reason: .cannotConnect))
        #expect(problem.id == "conn.refused")
        #expect(problem.headline == "Hermes isn't answering at mac-studio.local")
        #expect(problem.cause == "The computer was found, but nothing accepted the connection on port 8642.")
        #expect(problem.fix == [
            "On the computer running Hermes, run `hermes gateway` with API_SERVER_ENABLED=true.",
            "Set API_SERVER_HOST to an address this iPhone can reach: 0.0.0.0 or the Tailscale address, not 127.0.0.1.",
            "Check that the port in Edit Gateway matches API_SERVER_PORT.",
        ])
    }

    @Test func noRouteIsTheNetworkOrTailscale() {
        let lan = Self.gatewayProblem(HermesError.unreachable(host: "", reason: .noRoute))
        #expect(lan.id == "conn.unreachableHost")
        #expect(lan.headline == "mac-studio.local can't be reached from this iPhone")
        #expect(lan.cause == "There's no route to it: the network or a firewall blocks it.")
        #expect(lan.fix == ["Join the same network as the gateway."])

        let tailnet = Problem.of(
            HermesError.unreachable(host: "", reason: .noRoute), in: Problem.Context(host: "100.100.1.2", device: .iphone))
        #expect(tailnet.cause == "Tailscale is off on this iPhone, or the computer running Hermes is offline in Tailscale.")
    }

    @Test func aTimeoutMayBeASleepingComputer() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "", reason: .timedOut))
        #expect(problem.id == "conn.timeout")
        #expect(problem.headline == "mac-studio.local didn't answer in time")
        #expect(problem.cause == "The computer may be asleep, or a firewall is dropping the connection.")
        #expect(problem.actions == [.tryAgain, .copyDetails])
    }

    @Test func aTailnetTimeoutWithTailscaleOffHereSaysSo() {
        var context = Problem.Context(host: "100.100.1.2", port: 8642, device: .iphone)
        let off = Problem.of(HermesError.unreachable(host: "", reason: .timedOut), in: context)
        #expect(off.id == "conn.timeout")
        #expect(off.headline == "Tailscale is off on this iPhone")
        #expect(off.cause == "100.100.1.2 is a Tailscale address, and Tailscale isn't connected on this iPhone.")
        #expect(off.fix == ["Open the Tailscale app, turn it on and sign in to the same tailnet as the computer running Hermes. Then Try Again."])
        // With Tailscale up here, the computer may be asleep or off the tailnet.
        context.vpnUp = true
        let on = Problem.of(HermesError.unreachable(host: "", reason: .timedOut), in: context)
        #expect(on.headline == "100.100.1.2 didn't answer in time")
        #expect(on.fix.contains("Check Tailscale is on, on both devices."))
        // A short name that timed out with Tailscale off was found on the local network.
        let lan = Problem.of(HermesError.unreachable(host: "", reason: .timedOut),
                             in: Problem.Context(host: "nas", port: 8642, device: .iphone))
        #expect(lan.headline == "nas didn't answer in time")
    }

    @Test func certificatesSayWhatIsWrongWithThem() {
        func problem(_ certificate: HermesError.Certificate) -> Problem {
            Self.gatewayProblem(HermesError.unreachable(host: "", reason: .certificate(certificate)))
        }
        #expect(problem(.untrusted).headline == "mac-studio.local's certificate isn't trusted")
        #expect(problem(.expired).headline == "mac-studio.local's certificate has expired")
        #expect(problem(.expired).fix == ["Renew the certificate on the server in front of Hermes."])
        #expect(problem(.notYetValid).fix == ["Check the date and time on this iPhone."])
        #expect(problem(.untrusted).status == "Certificate needed")
    }

    @Test func aLostConnectionReconnects() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "", reason: .connectionLost))
        #expect(problem.id == "conn.lost")
        #expect(problem.headline == "The connection to mac-studio.local dropped")
    }

    @Test func somethingElseOnThePortIsNotHermes() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "", reason: .badResponse))
        #expect(problem.id == "conn.badResponse")
        #expect(problem.headline == "Something other than Hermes answered at mac-studio.local")

        let page = Self.gatewayProblem(HermesError.notFound(message: "<html><body>Not Found</body></html>"))
        #expect(page.id == "conn.notHermes")
        #expect(page.headline == "mac-studio.local isn't a Hermes gateway")
        #expect(page.cause == "A web server answered on port 8642, not Hermes.")
    }

    @Test func anUnknownReasonCarriesItsCodeAndNeverTheGatewayFix() {
        let problem = Self.gatewayProblem(HermesError.unreachable(host: "", reason: .other(code: -1)))
        #expect(problem.id == "conn.other")
        #expect(problem.headline == "Couldn't connect to mac-studio.local")
        #expect(problem.cause == "The system reported an error the app has no explanation for yet.")
        #expect(problem.fix == ["Check Again. If it keeps happening, copy the details into a bug report."])
        #expect(!problem.fix.joined().contains("hermes gateway"))
        #expect(problem.detail?.text == "\(NSURLErrorDomain) -1")
    }

    @Test func otherURLErrorsSayWhatTheirCodeMeans() {
        let badAddress = Self.gatewayProblem(URLError(.unsupportedURL))
        #expect(badAddress.id == "conn.other")
        #expect(badAddress.cause == "The address isn't one the app can open.")
        #expect(badAddress.actions == [.checkAgain, .editGateway, .copyDetails])
        let unreadable = Self.gatewayProblem(URLError(.cannotParseResponse))
        #expect(unreadable.cause == "mac-studio.local answered with something the app couldn't read.")
        #expect(unreadable.actions == [.checkAgain, .copyDetails])
        let redirects = Self.gatewayProblem(URLError(.httpTooManyRedirects))
        #expect(redirects.cause == "mac-studio.local sent the app on to another address it couldn't follow.")
    }

    @Test func aFailedHandshakeNamesItsCertificateProblem() {
        // The handshake's own Secure Transport code, on the error or under it.
        let expired = URLError(.secureConnectionFailed, userInfo: ["_kCFStreamErrorDomainKey": 3, "_kCFStreamErrorCodeKey": -9814])
        #expect(HermesError.reason(of: expired) == .certificate(.expired))
        #expect(Self.gatewayProblem(expired).headline == "mac-studio.local's certificate has expired")
        let underlying = NSError(domain: "kCFErrorDomainCFNetwork", code: -1200, userInfo: [
            "_kCFStreamErrorDomainKey": 3, "_kCFStreamErrorCodeKey": -9813,
        ])
        let untrusted = URLError(.secureConnectionFailed, userInfo: [NSUnderlyingErrorKey: underlying])
        #expect(HermesError.reason(of: untrusted) == .certificate(.untrusted))
        // A POSIX code in the stream error is never read as a certificate.
        let posix = URLError(.secureConnectionFailed, userInfo: ["_kCFStreamErrorDomainKey": 1, "_kCFStreamErrorCodeKey": -9814])
        #expect(HermesError.reason(of: posix) == .tls)
    }

    @Test func aHandshakeWithNothingToReadStillSaysItWasTheSecureConnection() {
        let problem = Self.gatewayProblem(URLError(.secureConnectionFailed))
        #expect(problem.id == "conn.tls")
        #expect(problem.headline == "Couldn't make a secure connection to mac-studio.local")
        #expect(problem.cause == "The secure connection (TLS) failed before Hermes answered.")
        #expect(problem.fix == ["Check the certificate and TLS settings on the server in front of Hermes, or use the gateway's Tailscale https address."])
        #expect(problem.detail?.text == "\(NSURLErrorDomain) -1200")
    }

    @Test func aBotModeRowWithNoHostNamesTheBackend() {
        let problem = Problem.of(BackendClient.Failure.signInRequired, in: Problem.Context(device: .iphone))
        #expect(problem.headline.hasPrefix("Bot Mode's backend "))
        #expect(!problem.headline.contains("the gateway"))
        let unreachable = Problem.of(HermesError.unreachable(host: "", reason: .timedOut), in: Problem.Context(place: .backend, device: .iphone))
        #expect(unreachable.headline == "Bot Mode's backend didn't answer in time")
    }

    @Test func aURLErrorKeepsItsRealReasonAndHost() {
        let error = URLError(.cannotFindHost)
        let problem = Problem.of(error, in: Problem.Context(host: "hermes.invalid", device: .iphone))
        #expect(problem.id == "conn.dns")
        #expect(problem.headline == "Can't find hermes.invalid")
    }

    @Test func serverAnswersAreHermesOrTheProxy() {
        let restarting = Self.gatewayProblem(HermesError.gatewayRestarting)
        #expect(restarting.id == "conn.restarting")
        #expect(restarting.headline == "Hermes is restarting")

        let proxy = Self.gatewayProblem(HermesError.server(status: 502, code: nil, message: "<html>Bad Gateway</html>"))
        #expect(proxy.id == "conn.proxyError")
        #expect(proxy.headline == "The server in front of Hermes answered 502")
        #expect(proxy.cause == "Hermes didn't answer it: `hermes gateway` may have stopped behind it.")

        let unavailable = Self.gatewayProblem(HermesError.server(status: 503, code: nil, message: nil))
        #expect(unavailable.cause == "It's unavailable right now.")

        let bare = Self.gatewayProblem(HermesError.server(status: 500, code: nil, message: nil))
        #expect(bare.id == "chat.server")
        #expect(bare.headline == "Hermes ran into a problem (500)")

        let worded = Self.gatewayProblem(HermesError.server(status: 500, code: nil, message: "Model provider failed\nTraceback…"))
        #expect(worded.id == "conn.serverError")
        #expect(worded.headline == "Hermes couldn't do that")
        #expect(worded.cause == "Model provider failed")
        #expect(worded.detail == Problem.Detail(domain: "HTTP", code: 500, status: 500))
    }

    @Test func anOldHermesSaysToUpdate() {
        var context = Self.gateway
        context.version = "0.18.0"
        let problem = Problem.of(HermesError.unsupportedServer, in: context)
        #expect(problem.id == "conn.tooOld")
        #expect(problem.headline == "Studio needs a newer Hermes")
        #expect(problem.cause == "Its Hermes Agent 0.18.0 is older than the app supports.")
        #expect(problem.actions == [.update, .checkAgain])
    }

    @Test func anUnreadableAnswerNeverShowsTheDecoder() {
        let problem = Self.gatewayProblem(HermesError.invalidResponse("/v1/runs: keyNotFound(CodingKeys(stringValue: \"id\"))"))
        #expect(problem.id == "conn.invalidResponse")
        #expect(problem.headline == "Hermes answered in a way the app can't read")
        #expect(problem.detail?.method == "/v1/runs")
        #expect(problem.explanation?.contains("keyNotFound") == false)

        let sentence = Self.gatewayProblem(HermesError.invalidResponse("Hermes sent an empty reply."))
        #expect(sentence.id == "chat.invalidWrap")
        #expect(sentence.headline == "Hermes sent an empty reply.")
    }

    // MARK: Keys and access (§6.2)

    @Test func keysAreMissingOrRejected() {
        let missing = Self.gatewayProblem(HermesError.missingAPIKey)
        #expect(missing.id == "key.missing")
        #expect(missing.headline == "No key for Studio on this iPhone")
        #expect(missing.actions == [.editGateway, .scanCode])

        let rejected = Self.gatewayProblem(HermesError.unauthorized)
        #expect(rejected.id == "key.rejected")
        #expect(rejected.headline == "Studio didn't accept the key")
        #expect(rejected.cause == "The key on this iPhone doesn't match the gateway's API_SERVER_KEY.")
        #expect(rejected.detail?.status == 401)

        var profile = Self.gateway
        profile.profile = "work"
        #expect(Problem.of(HermesError.unauthorized, in: profile).cause == "Profile addresses (/p/work) need that profile's own key.")
    }

    @Test func aProfileAddressNamesItsProfile() throws {
        let context = Problem.Context(try #require(URL(string: "https://studio.example.com/p/work")))
        #expect(context.profile == "work")
        #expect(context.port == 443)
        #expect(context.host == "studio.example.com")
    }

    @Test func aLockedKeychainIsNotAMissingKey() {
        let locked = Self.gatewayProblem(KeychainStore.Failure.unexpectedStatus(errSecInteractionNotAllowed))
        #expect(locked.id == "key.keychainRead")
        #expect(locked.tone == .warning)
        #expect(locked.headline == "Unlock this iPhone to connect")

        let other = Self.gatewayProblem(KeychainStore.Failure.unexpectedStatus(errSecDecode))
        #expect(other.headline == "Hermes couldn't read Studio's key")
        #expect(other.detail == Problem.Detail(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)))

        let write = Problem.keychainWrite(.unexpectedStatus(errSecDecode), what: "the key", in: Self.gateway)
        #expect(write.headline == "Hermes couldn't save the key on this iPhone")
    }

    /// The status a refused read recorded rides on `keychainUnavailable`, so the banner and the
    /// sidebar say "Unlock" for a locked device, not only the Keychain's own failure.
    @Test func anUnreadableKeySaysUnlockOnlyWhenTheDeviceIsLocked() {
        let locked = Self.gatewayProblem(HermesError.keychainUnavailable(status: errSecInteractionNotAllowed))
        #expect(locked.id == "key.keychainRead")
        #expect(locked.tone == .warning)
        #expect(locked.headline == "Unlock this iPhone to connect")
        #expect(locked.fix == ["Hermes connects when you unlock."])
        #expect(locked.detail == Problem.Detail(domain: NSOSStatusErrorDomain, code: -25308))
        let onMac = Problem.of(HermesError.keychainUnavailable(status: -25308), in: Problem.Context(name: "Studio", device: .mac))
        #expect(onMac.headline == "Unlock this Mac to connect")

        for status in [OSStatus(-34018), nil] {
            let other = Self.gatewayProblem(HermesError.keychainUnavailable(status: status))
            #expect(other.id == "key.keychainRead")
            #expect(other.headline == "Hermes couldn't read Studio's key")
            #expect(other.actions.contains(.tryAgain))
            #expect(other.detail == status.map { Problem.Detail(domain: NSOSStatusErrorDomain, code: Int($0)) })
        }
        #expect(HermesError.keychainUnavailable().isTransient)
        #expect(HermesError.keychainUnavailable(status: -25308).isTransient)
    }

    /// Bot Mode's sign-in, refused by a locked device, waits for the unlock (`bot.keychain`).
    @Test func botModesUnreadableSignInWaitsForTheUnlock() {
        let locked = Self.backendProblem(HermesError.keychainUnavailable(status: errSecInteractionNotAllowed))
        #expect(locked.id == "bot.keychain")
        #expect(locked.headline == "Hermes couldn't read Bot Mode's sign-in")
        #expect(locked.fix == ["Hermes connects when you unlock."])
        #expect(locked.detail == Problem.Detail(domain: NSOSStatusErrorDomain, code: -25308))

        let other = Self.backendProblem(HermesError.keychainUnavailable(status: -34018))
        #expect(other.id == "bot.keychain")
        #expect(other.fix != ["Hermes connects when you unlock."])
        #expect(other.detail == Problem.Detail(domain: NSOSStatusErrorDomain, code: -34018))
    }

    @Test func accessRefusalsNameTheAccessGateway() {
        func problem(_ refusal: AccessRefusal) -> Problem {
            Self.gatewayProblem(HermesError.accessRefused(host: "access.example.com", refusal))
        }
        let context = Problem.Context(name: "Studio", device: .iphone)
        #expect(Problem.of(HermesError.accessRefused(host: "access.example.com", .signInNeeded), in: context).cause
            == "An access gateway at access.example.com stands in front of Hermes and asks for a sign-in.")
        #expect(problem(.signInNeeded).headline == "Sign in to reach Studio")
        #expect(problem(.signInExpired).id == "access.signInExpired")
        #expect(problem(.tokenRejected).id == "access.tokenRejected")
        #expect(problem(.certificateNeeded).id == "cert.needed")
        #expect(problem(.certificateRejected).id == "cert.rejected")
        #expect(problem(.certificateExpired(Date(timeIntervalSince1970: 0))).id == "cert.expired")
    }

    // MARK: Bot Mode (§7.2)

    @Test func theBackendNamesItsRealHost() {
        let refused = Self.backendProblem(HermesError.unreachable(host: "mac-studio.local", reason: .cannotConnect))
        #expect(refused.id == "conn.refused")
        #expect(refused.family == .botMode)
        #expect(refused.headline == "Bot Mode: Hermes isn't answering at mac-studio.local")
        #expect(refused.fix == ["Run `hermes serve --host 0.0.0.0` on mac-studio.local."])
        #expect(refused.fallback == "Chats still work.")
        #expect(!refused.headline.contains("the Hermes backend"))

        let dns = Self.backendProblem(URLError(.cannotFindHost))
        #expect(dns.headline == "Bot Mode: Can't find mac-studio.local")
        #expect(dns.actions.contains(.editBackend))
    }

    @Test func botModeStopStatesSayWhyAndOfferTheirOneFix() {
        let wrong = Problem.botWrongServer(address: "mac-studio.local:8642", in: Self.backend)
        #expect(wrong.id == "bot.wrongServer")
        #expect(wrong.headline == "Bot Mode's address is the gateway, not its backend")
        #expect(wrong.cause == "mac-studio.local:8642 answered as Hermes's API server.")
        #expect(wrong.actions == [.editBackend])
        #expect(!wrong.actions.contains(.retry))
        #expect(wrong.statusLine == "Needs you · Wrong address")

        var named = Self.backend
        named.name = "Studio"
        let missing = Problem.botSignInMissing(in: named)
        #expect(missing.id == "bot.signInMissing")
        #expect(missing.headline == "Sign in to Bot Mode on Studio")
        #expect(missing.cause == "No sign-in is saved on this iPhone.")
        #expect(missing.fix == ["Add the password or session token in Edit Gateway."])
        #expect(missing.buttons.primary == .signIn)

        var automatic = Self.backend
        automatic.signIn = .automatic
        let refused = Problem.botRefused(in: automatic)
        #expect(refused.id == "bot.refused")
        #expect(refused.cause == "The backend wants a sign-in now.")
        #expect(refused.statusLine == "Needs you · Sign-in needed")
    }

    @Test func busyBotsNameTheGatewayAndTheLastRealError() {
        var named = Self.backend
        named.name = "Linux Box"
        let quiet = Problem.botBusyGiveUp(last: nil, in: named)
        #expect(quiet.id == "bot.busyGiveUp")
        #expect(quiet.headline == "Your Bots haven't answered for 5 minutes")
        #expect(quiet.cause == "Linux Box may be overloaded, or `hermes serve` stopped there.")
        #expect(quiet.actions == [.retry, .copyDetails])
        #expect(!(quiet.cause ?? "").contains("The Mac"))

        let refused = Problem.of(HermesError.unreachable(host: "mac-studio.local", reason: .cannotConnect), in: named)
        let after = Problem.botBusyGiveUp(last: refused, in: named)
        #expect(after.cause == refused.cause ?? refused.message)
        #expect(after.fix == refused.fix)
        #expect(after.detail == refused.detail)
        #expect(Problem.botRefreshLine(Problem.botSignInMissing(in: named)) == "Couldn't refresh your Bots · Sign-in needed")
    }

    /// The quiet line's button fixes what only the person can, and stays Retry for what Bot Mode
    /// tries again by itself (`bot.refreshSilent`, `bot.loadedHidden`).
    @Test func theRefreshLineOffersTheFixRetryCant() {
        func action(_ error: any Error) -> Problem.Action { Self.backendProblem(error).botRefreshAction }
        func access(_ refusal: AccessRefusal) -> Problem.Action { action(HermesError.accessRefused(host: "mac-studio.local", refusal)) }
        func away(_ reason: HermesError.Reason) -> Problem.Action { action(HermesError.unreachable(host: "mac-studio.local", reason: reason)) }

        #expect(Problem.botRefused(in: Self.backend).botRefreshAction == .editSignIn)
        #expect(action(GatewaySocket.Failure.closed("Refused.", kind: .signInRefused)) == .editSignIn)
        #expect(action(BackendClient.Failure.tokenNotFound) == .signIn)
        #expect(Problem.botSignInMissing(in: Self.backend).botRefreshAction == .signIn)
        #expect(Problem.botWrongServer(address: "mac-studio.local:8642", in: Self.backend).botRefreshAction == .editBackend)
        #expect(action(GatewaySocket.Failure.closed("Not allowed.", kind: .originRefused)) == .checkAgain)
        #expect(access(.signInNeeded) == .signIn)
        #expect(access(.signInExpired) == .signIn)
        #expect(access(.tokenRejected) == .access)
        #expect(access(.certificateNeeded) == .importCertificate)
        #expect(away(.localNetworkDenied) == .openSettings(.localNetwork))

        #expect(away(.cannotConnect) == .retry)
        #expect(away(.timedOut) == .retry)
        #expect(action(URLError(.cannotFindHost)) == .retry)
        #expect(action(URLError(.networkConnectionLost)) == .retry)
        #expect(action(URLError(.badServerResponse)) == .retry)
        #expect(action(BackendClient.Failure.notHermes) == .retry)
        #expect(action(BackendClient.Failure.http(502, nil)) == .retry)
        #expect(action(BackendClient.Failure.http(500, "Something broke")) == .retry)
        #expect(action(GatewaySocket.Failure.timedOut(method: "profiles.list")) == .retry)
        #expect(action(GatewaySocket.Failure.closed("Lost.", kind: .lost)) == .retry)
        #expect(action(HermesError.invalidResponse("auth/ws-ticket")) == .retry)
        #expect(Problem.botBusyGiveUp(last: nil, in: Self.backend).botRefreshAction == .retry)
    }

    /// The card behind the line keeps the row whole and adds Check Again once.
    @Test func theRefreshLinesCardChecksAgain() {
        let withheld = Self.backendProblem(BackendClient.Failure.tokenNotFound)
        let shown = withheld.withCheckAgain()
        #expect(shown.actions == [.signIn, .copySteps, .checkAgain])
        #expect(shown.buttons.primary == .signIn)
        #expect(shown.id == withheld.id && shown.fix == withheld.fix && shown.cause == withheld.cause)
        #expect(shown.statusLine == withheld.statusLine && shown.fallback == withheld.fallback && shown.detail == withheld.detail)
        #expect(shown.withCheckAgain() == shown)
    }

    @Test func backendFailuresHaveTheirRows() {
        let notHermes = Self.backendProblem(BackendClient.Failure.notHermes)
        #expect(notHermes.id == "bot.notHermes")
        #expect(notHermes.headline == "mac-studio.local:9119 isn't Hermes's backend")

        let token = Self.backendProblem(BackendClient.Failure.tokenNotFound)
        #expect(token.id == "bot.tokenWithheld")
        #expect(token.headline == "Bot Mode needs the session token")
        #expect(token.cause == "Hermes 0.23 and later don't share the token with apps.")

        let password = Self.backendProblem(BackendClient.Failure.invalidCredentials)
        #expect(password.id == "bot.refused")
        #expect(password.headline == "mac-studio.local refused Bot Mode's password")

        var tokenContext = Self.backend
        tokenContext.signIn = .token
        let refusedToken = Problem.of(BackendClient.Failure.signInRequired, in: tokenContext)
        #expect(refusedToken.cause == "The token changed when Hermes restarted, or it was mistyped.")
        #expect(refusedToken.fix == ["Enter it again in Edit Gateway. Bot Mode stopped trying until you do."])

        #expect(Self.backendProblem(BackendClient.Failure.rateLimited).headline == "Too many sign-in attempts")

        let noSession = Self.backendProblem(BackendClient.Failure.http(200, BackendClient.Failure.noSessionMessage))
        #expect(noSession.id == "bot.noSession")
        #expect(noSession.headline == "mac-studio.local signed in but didn't start a session")

        let gap = Self.backendProblem(BackendClient.Failure.http(404, "No such API endpoint"))
        #expect(gap.id == "bot.versionGap")

        let busy = Self.backendProblem(BackendClient.Failure.http(503, nil))
        #expect(busy.id == "conn.proxyError")
        #expect(busy.headline == "Bot Mode: The server in front of Hermes answered 503")

        let bare = Self.backendProblem(BackendClient.Failure.http(500, nil))
        #expect(bare.id == "bot.httpBare")
        #expect(bare.headline == "mac-studio.local answered internal server error (500)")

        let worded = Self.backendProblem(BackendClient.Failure.http(400, "Profile not found"))
        #expect(worded.id == "bot.httpMessage")
        #expect(worded.headline == "Profile not found")
    }

    @Test func socketClosesSayWhyTheyClosed() {
        let signIn = Self.backendProblem(GatewaySocket.Failure.signInRefused("mac-studio.local"))
        #expect(signIn.id == "bot.close4401")
        #expect(signIn.detail == Problem.Detail(domain: "GatewaySocket.close", code: 4401))
        #expect(signIn.headline == "mac-studio.local refused Bot Mode's session token")

        let origin = Self.backendProblem(GatewaySocket.Failure.originRefused("mac-studio.local"))
        #expect(origin.id == "bot.close4403")
        #expect(origin.headline == "mac-studio.local didn't allow this iPhone's connection")

        let lost = Self.backendProblem(GatewaySocket.Failure.lost("mac-studio.local"))
        #expect(lost.id == "bot.closed")
        #expect(lost.headline == "Reconnecting…")

        let handshake = Self.backendProblem(GatewaySocket.Failure.handshakeTimedOut)
        #expect(handshake.id == "bot.handshake")
        #expect(handshake.headline == "mac-studio.local didn't answer in time")

        let rpc = Self.backendProblem(GatewaySocket.Failure.timedOut(method: "session.create"))
        #expect(rpc.id == "bot.rpcTimeout")
        #expect(rpc.detail?.method == "session.create")
    }

    // MARK: A Bot's chat (§7.2)

    @Test func aRefusedSignInInABotChatSaysWhatTheChatWaitsFor() {
        let refusals = [BackendLink.SignIn.token, .password, .automatic].map { signIn in
            var context = Self.backend
            context.signIn = signIn
            return Problem.botRefused(in: context)
        } + [
            Self.backendProblem(GatewaySocket.Failure.signInRefused("mac-studio.local")),
            Self.backendProblem(BackendClient.Failure.tokenNotFound),
            Problem.botSignInMissing(in: Self.backend),
        ]
        #expect(refusals.map(\.id) == [
            "bot.refused", "bot.refused", "bot.refused", "bot.close4401", "bot.tokenWithheld", "bot.signInMissing",
        ])
        for refused in refusals {
            // The sidebar and Setup keep the line written for them.
            #expect(refused.fallback == "Chats still work.")
            let inChat = refused.inBotChat()
            #expect(inChat.fallback == "Gateway chats still work. Sign in to Bot Mode to message here.")
            expectOnlyTheFallbackChanged(from: refused, to: inChat)
        }
    }

    @Test func otherBotModeProblemsInABotChatNameTheChatsThatWork() {
        let problems = [
            Self.backendProblem(HermesError.unreachable(host: "mac-studio.local", reason: .cannotConnect)),
            Self.backendProblem(GatewaySocket.Failure.originRefused("mac-studio.local")),
            Self.backendProblem(GatewaySocket.Failure.lost("mac-studio.local")),
            Problem.botWrongServer(address: "mac-studio.local:8642", in: Self.backend),
        ]
        for problem in problems {
            #expect(problem.fallback == "Chats still work.")
            let inChat = problem.inBotChat()
            #expect(inChat.fallback == "Gateway chats still work.")
            expectOnlyTheFallbackChanged(from: problem, to: inChat)
        }
    }

    @Test func aBotChatLeavesEveryOtherProblemAlone() {
        let connection = Self.gatewayProblem(HermesError.unreachable(host: "mac-studio.local", reason: .cannotConnect))
        #expect(connection.family == .connection)
        #expect(connection.inBotChat() == connection)

        // No fallback stays no fallback, and one with its own words keeps them.
        let stopped = Problem.gatewayUnavailable(reason: nil, in: Self.backend)
        #expect(stopped.family == .botMode)
        #expect(stopped.fallback == nil)
        #expect(stopped.inBotChat() == stopped)
        let form = Problem.botRefused(in: Self.backend).inForm(botMode: true)
        #expect(form.fallback == "Chats work without Bot Mode.")
        #expect(form.inBotChat() == form)

        let once = Problem.botRefused(in: Self.backend).inBotChat()
        #expect(once.inBotChat() == once)
    }

    private func expectOnlyTheFallbackChanged(from problem: Problem, to inChat: Problem) {
        #expect(inChat.id == problem.id)
        #expect(inChat.headline == problem.headline)
        #expect(inChat.cause == problem.cause)
        #expect(inChat.fix == problem.fix)
        #expect(inChat.actions == problem.actions)
        #expect(inChat.detail == problem.detail)
        #expect(inChat.status == problem.status)
        #expect(inChat.emphasis == problem.emphasis)
    }

    /// Every combination: only a chat that's offline on a busy Mac, with no sign-in to give, waits
    /// on the Mac.
    @Test(arguments: 0..<16)
    func theComposerWaitsOnABusyMacOnlyWhenNoSignInIsNeeded(_ bits: Int) {
        let isOffline = bits & 1 != 0, isBusy = bits & 2 != 0
        let botMode = bits & 4 != 0, access = bits & 8 != 0
        let waits = Problem.waitsOnBusyMac(
            isOffline: isOffline, isBusy: isBusy, botModeNeedsSignIn: botMode, accessNeedsSignIn: access)
        #expect(waits == (bits == 3))
    }

    @Test func closeKindsTravelWithTheClose() {
        #expect(GatewaySocket.Failure.signInRefused("h").closeKind == .signInRefused)
        #expect(GatewaySocket.Failure.originRefused("h").closeKind == .originRefused)
        #expect(GatewaySocket.Failure.lost("h").closeKind == .lost)
        #expect(GatewaySocket.Failure.disconnected("h").closeKind == .lost)
        #expect(GatewaySocket.Failure.closed("Something else.").closeKind == nil)
        #expect(GatewaySocket.Failure.notConnected.closeKind == nil)
        // The kind is never read back from the words: a reason that happens to say "sign-in"
        // isn't a refused sign-in.
        #expect(GatewaySocket.Failure.closed("h refused Bot Mode's sign-in. Sign in again in Edit Gateway.").closeKind == nil)
    }

    @Test func rpcCodesMapToRows() {
        let gap = Self.gatewayProblem(GatewayRPCError(code: -32601, message: "Unknown method: board.list"))
        #expect(gap.id == "bot.versionGap")

        let restarting = Self.gatewayProblem(GatewayRPCError(code: 5035, message: "restarting"))
        #expect(restarting.id == "conn.restarting")

        let unknown = Self.gatewayProblem(GatewayRPCError(code: 4999, message: "Nope\u{202E}evil\nmore"))
        #expect(unknown.id == "chat.rpcFallback")
        #expect(unknown.headline == "Hermes refused this (4999)")
        #expect(unknown.cause?.contains("\u{202E}") == false)
    }

    // MARK: Notifications, widgets, voice, plugins and files

    @Test func pushPluginFailures() {
        #expect(Self.gatewayProblem(AppPushClient.Failure.notInstalled).headline == "Needs the Hermes app plugin to send notifications")
        #expect(Self.gatewayProblem(AppPushClient.Failure.refused("unknown device")).headline
            == "The app's push plugin on Studio refused: unknown device")
        #expect(Self.gatewayProblem(AppPushClient.Failure.refused("")).headline == "The app's push plugin refused without saying why")
        #expect(Self.gatewayProblem(AppPushClient.Failure.malformed).id == "push.malformed")
    }

    @Test func widgetPluginFailures() {
        let missing = Self.gatewayProblem(AppWidgetsClient.Failure.notInstalled)
        #expect(missing.id == "widget.readFailed")
        #expect(missing.headline == "Couldn't check widgets on Studio")
        #expect(missing.cause == "The Hermes widgets plugin isn't installed there.")
    }

    @Test func voicePluginAndFileRefusals() {
        let voice = Problem.transcription(HermesError.server(status: 500, code: nil, message: "No speech-to-text provider configured."))
        #expect(voice.id == "voice.transcribeFailed")
        #expect(voice.headline == "Couldn't transcribe it")
        #expect(voice.cause == "No speech-to-text provider configured.")

        let plugin = Problem.pluginInstall(PluginInstallFailure(message: "Clone timed out"), gateway: "Studio")
        #expect(plugin.headline == "Studio couldn’t download it from GitHub. Check that it’s online, then try again.")

        let file = Self.gatewayProblem(FileRefusal(name: "report.zip", GatewayRPCError(code: 5028, message: "[Errno 28] No space left on device")))
        #expect(file.id == "file.refused")
        #expect(file.tone == .refusal)
        #expect(file.headline == "Hermes couldn't save “report.zip”: its computer is out of disk space.")
    }

    @Test func cancellationIsNotAnError() {
        #expect(Problem.of(CancellationError()).tone == .warning)
    }

    // MARK: Details and descriptions

    @Test func detailsCarryNoAddressOrKey() {
        let problems = [
            Self.gatewayProblem(HermesError.unreachable(host: "secret-host.example.com", reason: .cannotConnect)),
            Self.gatewayProblem(URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://secret-host.example.com/?key=abc")!])),
            Self.backendProblem(BackendClient.Failure.http(500, nil)),
        ]
        for problem in problems {
            let text = problem.detail?.text ?? ""
            #expect(!text.contains("secret-host"))
            #expect(!text.contains("key="))
        }
    }

    @Test func errorDescriptionsReadFromTheSameRow() {
        let error = HermesError.unreachable(host: "mac-studio.local", reason: .nameNotFound)
        #expect(error.errorDescription == "Can't find mac-studio.local.")
        #expect(error.recoverySuggestion?.hasPrefix("No server by that name answered.") == true)
        #expect(HermesError.unauthorized.errorDescription == HermesError.unauthorized.problem.message)
        // Hermes's own words stay as it gave them.
        #expect(HermesError.server(status: 500, code: nil, message: "Model provider failed").errorDescription == "Model provider failed")
    }
}

@Suite("Problems in the pairing sheet")
struct PairingProblemTests {
    @Test func pairingKeepsOnlyButtonsThatWorkBeforeSaving() {
        let context = Problem.Context(URL(string: "http://studio.tail0.ts.net:8642")!, name: "Studio Mac", device: .iphone)
        let dns = Problem.of(HermesError.unreachable(host: "studio.tail0.ts.net", reason: .nameNotFound), in: context)
        let shown = dns.inForm(botMode: false)
        #expect(shown.id == "conn.dns")
        #expect(shown.cause == dns.cause)
        #expect(shown.actions == [.checkAgain, .copyDetails])
        #expect(shown.fallback == nil)
    }

    @Test func aBotModeRowSaysChatsStillWork() {
        let backend = Problem.Context(URL(string: "http://studio.local:9119")!, place: .backend, name: "Studio Mac", device: .iphone)
        let shown = Problem.botRefused(in: backend).inForm(botMode: true)
        #expect(shown.actions.isEmpty)
        #expect(shown.fallback == "Chats work without Bot Mode.")
        #expect(shown.status == "Sign-in needed")
    }
}

@Suite("Problems in Edit Gateway and the Mac welcome")
struct FormAndWelcomeProblemTests {
    @Test func aTokenTypedWrongReadsAsOneLine() {
        let draft = Problem.accessDraft("Paste the service token's secret, not its ID.")
        #expect(draft.id == "access.draft")
        #expect(draft.message == "Paste the service token's secret, not its ID.")
        #expect(draft.actions.isEmpty)
    }

    @Test func anotherAppOnThePortSaysWhichPortAndHowToMoveIt() {
        let other = Problem.welcomeOther(port: 8642)
        #expect(other.headline == "Another app is using port 8642")
        #expect(other.fix.first?.contains("API_SERVER_PORT") == true)
        #expect(other.actions == [.checkAgain])
    }

    @Test func noKeySaysWhereToSetIt() {
        let missing = Problem.welcomeNoKey
        #expect(missing.headline == "Hermes Agent on this Mac has no API key")
        #expect(missing.explanation?.contains("hermes gateway restart") == true)
        #expect(missing.actions == [.checkAgain])
    }

    @Test func aWelcomeFailureReadsAsItsCause() {
        let context = Problem.Context(URL(string: "http://127.0.0.1:8642")!, name: "This Mac", device: .mac)
        let down = Problem.of(HermesError.unreachable(host: "127.0.0.1", reason: .cannotConnect), in: context)
        #expect(down.id == "conn.refused")
        #expect(down.explanation != nil)
    }
}
