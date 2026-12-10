import Foundation
import Network
import Testing
@testable import HermesKit

/// The connection check walks the ladder in `docs/errors.md` §3.1 and names the first step that
/// fails. Every probe here is a stub: nothing touches the network.
@Suite("Connection check")
struct ConnectionCheckTests {
    /// Counts the probes a run called, so a test can tell a skipped step from a passing one.
    actor Calls {
        private(set) var names: [String] = []
        func add(_ name: String) { names.append(name) }
    }

    private static func environment(
        calls: Calls,
        path: ConnectionCheck.PathSnapshot = .init(status: .online),
        resolve: ConnectionCheck.Resolution = .addresses(["192.168.1.20"]),
        connect: HermesError.Reason? = nil,
        tls: HermesError.Reason? = nil,
        answer: (@Sendable (Problem.Context) -> Problem?)? = nil,
        signIn: (@Sendable (Problem.Context) -> Problem?)? = nil
    ) -> ConnectionCheck.Environment {
        var signInProbe: (@Sendable (Problem.Context) async -> Problem?)?
        if let signIn {
            signInProbe = { context in await calls.add("signIn"); return signIn(context) }
        }
        return ConnectionCheck.Environment(
            path: { await calls.add("path"); return path },
            resolve: { _ in await calls.add("resolve"); return resolve },
            connect: { _, _ in await calls.add("connect"); return connect },
            tls: { _, _ in await calls.add("tls"); return tls },
            answer: { context in await calls.add("answer"); return answer?(context) },
            signIn: signInProbe
        )
    }

    private static func run(_ address: String, _ environment: ConnectionCheck.Environment) async throws -> ConnectionCheck.Report {
        let check = ConnectionCheck(url: try #require(URL(string: address)), environment: environment)
        return try #require(await check.run())
    }

    @Test func everyStepPassingNamesNoProblem() async throws {
        let calls = Calls()
        let report = try await Self.run(
            "https://mac-studio.example.com:8642",
            Self.environment(calls: calls, signIn: { _ in nil }))
        #expect(report.problem == nil)
        #expect(report.steps.map(\.step) == ConnectionCheck.Step.allCases)
        #expect(report.steps.allSatisfy { $0.outcome == .ok })
        #expect(await calls.names == ["path", "resolve", "connect", "tls", "answer", "signIn"])
    }

    @Test func offlineSkipsEverythingAfterIt() async throws {
        let calls = Calls()
        let report = try await Self.run(
            "http://mac-studio.local:8642", Self.environment(calls: calls, path: .init(status: .offline)))
        #expect(report.problem?.id == "conn.offline")
        #expect(report.problem?.headline == "This \(Problem.Context.thisDevice == .mac ? "Mac" : "iPhone") is offline")
        #expect(report.steps.dropFirst().allSatisfy { $0.outcome == .skipped })
        #expect(await calls.names == ["path"])
    }

    @Test func aPathRefusalNamesTheSetting() async throws {
        let mobile = try await Self.run(
            "http://192.168.1.20:8642", Self.environment(calls: Calls(), path: .init(status: .mobileDataOff)))
        #expect(mobile.problem?.id == "conn.mobileData")
        #expect(mobile.problem?.actions.first == .openSettings(.mobileData))

        let wifi = try await Self.run(
            "http://192.168.1.20:8642", Self.environment(calls: Calls(), path: .init(status: .wifiOff)))
        #expect(wifi.problem?.id == "conn.wifi")

        let local = try await Self.run(
            "http://192.168.1.20:8642", Self.environment(calls: Calls(), path: .init(status: .localNetworkDenied)))
        #expect(local.problem?.id == "conn.localNetwork")
        #expect(local.problem?.actions.first == .openSettings(.localNetwork))
    }

    @Test func aNameThatDoesNotResolveIsATypoOrAnotherNetwork() async throws {
        let calls = Calls()
        let report = try await Self.run(
            "http://mac-studoi.example.com:8642", Self.environment(calls: calls, resolve: .notFound))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.dns")
        #expect(problem.headline == "Can't find mac-studoi.example.com")
        #expect(problem.cause?.hasPrefix("No server by that name answered.") == true)
        #expect(report.outcome(of: .nameLookup) == .failed(problem))
        #expect(report.outcome(of: .connect) == .skipped)
        #expect(!report.tailnet)
        #expect(await calls.names == ["path", "resolve"])
    }

    @Test func aTailnetNameThatDoesNotResolveGivesTheMagicDNSFix() async throws {
        let report = try await Self.run(
            "http://mac-studio.tail1234.ts.net:8642",
            Self.environment(calls: Calls(), path: .init(status: .online, vpnUp: true), resolve: .notFound))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.dns")
        #expect(problem.cause?.hasPrefix("MagicDNS isn't answering on this") == true)
        #expect(problem.fix.first?.hasPrefix("Open Tailscale and turn it on.") == true)
        #expect(report.tailnet)
    }

    @Test func aMagicDNSShortNameWithTailscaleOffSaysTailscaleIsOff() async throws {
        let report = try await Self.run(
            "http://mac-studio:8642", Self.environment(calls: Calls(), resolve: .timedOut))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.dns")
        #expect(problem.cause?.contains("Tailscale is off on this") == true)
        #expect(report.tailnet)
    }

    @Test func aNameResolvingToATailscaleAddressFlagsTheTailnet() async throws {
        let report = try await Self.run(
            "http://studio.example.com:8642",
            Self.environment(calls: Calls(), resolve: .addresses(["100.101.102.103"]), connect: .noRoute))
        let problem = try #require(report.problem)
        #expect(report.tailnet)
        #expect(problem.id == "conn.unreachableHost")
        #expect(problem.cause?.hasPrefix("Tailscale is off on this") == true)
    }

    @Test func anAddressNeedsNoLookup() async throws {
        let calls = Calls()
        let report = try await Self.run("http://100.64.0.7:8642", Self.environment(calls: calls))
        #expect(report.outcome(of: .nameLookup) == .ok)
        #expect(report.tailnet)
        #expect(await !calls.names.contains("resolve"))
    }

    @Test func nothingListeningOnThePortGivesTheGatewayFix() async throws {
        let calls = Calls()
        let report = try await Self.run(
            "http://192.168.1.20:8642", Self.environment(calls: calls, connect: .cannotConnect))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.refused")
        #expect(problem.headline == "Hermes isn't answering at 192.168.1.20")
        #expect(problem.cause == "The computer was found, but nothing accepted the connection on port 8642.")
        #expect(problem.fix.first == "On the computer running Hermes, run `hermes gateway` with API_SERVER_ENABLED=true.")
        #expect(report.outcome(of: .answer) == .skipped)
        #expect(await calls.names == ["path", "connect"])
    }

    @Test func aConnectionThatTimesOutSaysTheComputerMayBeAsleep() async throws {
        let report = try await Self.run(
            "http://192.168.1.20:8642", Self.environment(calls: Calls(), connect: .timedOut))
        #expect(report.problem?.id == "conn.timeout")
        #expect(report.problem?.tone == .warning)
    }

    @Test func tlsRunsOnlyForHTTPS() async throws {
        let calls = Calls()
        let plain = try await Self.run("http://192.168.1.20:8642", Self.environment(calls: calls, tls: .tls))
        #expect(plain.problem == nil)
        #expect(plain.outcome(of: .tls) == .skipped)
        #expect(await !calls.names.contains("tls"))
    }

    @Test func anExpiredCertificateNamesTheHost() async throws {
        let report = try await Self.run(
            "https://hermes.example.com", Self.environment(calls: Calls(), tls: .certificate(.expired)))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.tls")
        #expect(problem.headline == "hermes.example.com's certificate has expired")
        #expect(report.outcome(of: .answer) == .skipped)
    }

    @Test func somethingOtherThanHermesAnsweringFailsTheAnswerStep() async throws {
        let report = try await Self.run(
            "http://192.168.1.20:8080",
            Self.environment(calls: Calls(), answer: { Problem.notHermes(in: $0, detail: nil) }))
        let problem = try #require(report.problem)
        #expect(problem.id == "conn.notHermes")
        #expect(problem.cause == "A web server answered on port 8080, not Hermes.")
        #expect(report.outcome(of: .signIn) == .skipped)
    }

    @Test func aRejectedKeyFailsTheSignInStep() async throws {
        let report = try await Self.run(
            "http://192.168.1.20:8642",
            Self.environment(calls: Calls(), signIn: { Problem.of(HermesError.unauthorized, in: $0) }))
        #expect(report.problem?.id == "key.rejected")
        #expect(report.outcome(of: .answer) == .ok)
    }

    @Test func noCredentialSkipsTheSignInStep() async throws {
        let report = try await Self.run("http://192.168.1.20:8642", Self.environment(calls: Calls()))
        #expect(report.problem == nil)
        #expect(report.outcome(of: .signIn) == .skipped)
    }

    @Test func eachStepIsReportedAsItFinishes() async throws {
        let seen = Calls()
        let check = ConnectionCheck(
            url: try #require(URL(string: "http://192.168.1.20:8642")),
            environment: Self.environment(calls: Calls(), connect: .cannotConnect))
        let report = try #require(await check.run { result in
            Task { await seen.add(result.step.rawValue) }
        })
        #expect(report.steps.count == ConnectionCheck.Step.allCases.count)
        // The callbacks hop to the actor in their own tasks; give them a moment to land.
        var tries = 0
        while await seen.names.count < report.steps.count, tries < 100 {
            tries += 1
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await Set(seen.names) == Set(ConnectionCheck.Step.allCases.map(\.rawValue)))
    }

    /// A probe that waits until the test lets it go, or its task is cancelled.
    actor Gate {
        private var started: CheckedContinuation<Void, Never>?
        private var hasStarted = false
        func enter() { hasStarted = true; started?.resume(); started = nil }
        func waitUntilEntered() async {
            if hasStarted { return }
            await withCheckedContinuation { started = $0 }
        }
    }

    private static func slowEnvironment(_ gate: Gate) -> ConnectionCheck.Environment {
        ConnectionCheck.Environment(
            path: { .init(status: .online) },
            resolve: { _ in
                await gate.enter()
                try? await Task.sleep(for: .seconds(30))
                return .addresses(["192.168.1.20"])
            },
            connect: { _, _ in nil },
            tls: { _, _ in nil },
            answer: { _ in nil }
        )
    }

    @Test func aNewerRunSupersedesTheOneInFlight() async throws {
        let gate = Gate()
        let check = ConnectionCheck(
            url: try #require(URL(string: "http://mac-studio.example.com:8642")), environment: Self.slowEnvironment(gate))
        let first = Task { await check.run() }
        await gate.waitUntilEntered()
        let second = Task { await check.run() }
        #expect(await first.value == nil)
        second.cancel()
        #expect(await second.value == nil)
    }

    @Test func cancelStopsTheRun() async throws {
        let gate = Gate()
        let check = ConnectionCheck(
            url: try #require(URL(string: "http://mac-studio.example.com:8642")), environment: Self.slowEnvironment(gate))
        let run = Task { await check.run() }
        await gate.waitUntilEntered()
        await check.cancel()
        #expect(await run.value == nil)
    }

    @Test func cancellingTheCallerStopsTheRun() async throws {
        let gate = Gate()
        let check = ConnectionCheck(
            url: try #require(URL(string: "http://mac-studio.example.com:8642")), environment: Self.slowEnvironment(gate))
        let run = Task { await check.run() }
        await gate.waitUntilEntered()
        run.cancel()
        #expect(await run.value == nil)
    }

    @Test func certificateCodesMapToTheThreeTheAppTellsApart() {
        #expect(HermesError.Certificate(status: -9814) == .expired)
        #expect(HermesError.Certificate(status: -9815) == .notYetValid)
        #expect(HermesError.Certificate(status: -9813) == .untrusted)
        #expect(HermesError.Certificate(status: -9806) == nil)
        #expect(LiveProbes.reason(of: .posix(.ECONNREFUSED)) == .cannotConnect)
        #expect(LiveProbes.reason(of: .posix(.EHOSTUNREACH)) == .noRoute)
        #expect(LiveProbes.reason(of: .tls(-9814)) == .certificate(.expired))
        #expect(LiveProbes.reason(of: .tls(-9806)) == .tls)
    }

    @Test func anUnresolvableInvalidNameIsNotFound() async {
        // `.invalid` never resolves (RFC 6761), so this needs no network.
        let resolution = await LiveProbes.resolve("hermes.invalid", timeout: .seconds(5))
        #expect(resolution == .notFound || resolution == .timedOut)
    }

    /// A plain-http refusal is told apart from a name that doesn't exist by looking the name up
    /// first; an address is never looked up, and other failures pass through.
    @Test func anHTTPRefusalLooksTheNameUpFirst() async {
        func refused(_ host: String) -> HermesError { .unreachable(host: host, reason: .insecure) }
        let missing = await refused("hermes-gw.tail0f1e2d.ts.net").checkingName { _ in .notFound }
        #expect(missing == .unreachable(host: "hermes-gw.tail0f1e2d.ts.net", reason: .nameNotFound))
        let slow = await refused("studio").checkingName { _ in .timedOut }
        #expect(slow == .unreachable(host: "studio", reason: .nameNotFound))
        let found = await refused("hermes.example.com").checkingName { _ in .addresses(["203.0.113.7"]) }
        #expect(found == refused("hermes.example.com"))
        let address = await refused("100.101.102.103").checkingName { _ in .notFound }
        #expect(address == refused("100.101.102.103"))
        let refusedPort = HermesError.unreachable(host: "studio", reason: .cannotConnect)
        #expect(await refusedPort.checkingName { _ in .notFound } == refusedPort)
    }
}
