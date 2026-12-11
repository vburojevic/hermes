import Foundation
import Testing
@testable import HermesKit

/// "What Hermes checked" and the error views' buttons (`docs/errors.md` §2.2, §3.1): the rows a
/// connection check's results become, live and finished, in the design's words.
@Suite("Problem checklist")
struct ProblemChecklistTests {
    private static let gateway = Problem.Context(host: "studio-mac", port: 8642, name: "Studio Mac", device: .iphone)
    private static let local = Problem.Context(host: "studio-mac.local", port: 8642, name: "Studio Mac", device: .iphone)

    private static func unreachable(_ reason: HermesError.Reason, in context: Problem.Context = gateway) -> Problem {
        Problem.of(HermesError.unreachable(host: context.host ?? "", reason: reason), in: context)
    }

    // MARK: Steps

    @Test func tlsAppliesToHttpsAndTheSignInOnlyWithAKey() throws {
        let http = try #require(URL(string: "http://studio-mac:8642"))
        let https = try #require(URL(string: "https://studio-mac.example.ts.net"))
        #expect(ProblemChecklist.steps(for: http, signsIn: false) == [.network, .nameLookup, .connect, .answer])
        #expect(ProblemChecklist.steps(for: https, signsIn: true) == [.network, .nameLookup, .connect, .tls, .answer, .signIn])
    }

    // MARK: Rows

    @Test func aFailedLookupLeavesTheRestNotReached() {
        let problem = Self.unreachable(.nameNotFound)
        let rows = ProblemChecklist.rows(
            steps: [.network, .nameLookup, .connect, .answer, .signIn],
            results: [
                .init(step: .network, outcome: .ok), .init(step: .nameLookup, outcome: .failed(problem)),
                .init(step: .connect, outcome: .skipped), .init(step: .answer, outcome: .skipped),
                .init(step: .signIn, outcome: .skipped),
            ],
            running: false, context: Self.gateway, tailnet: true)
        #expect(rows.map(\.state) == [.passed, .failed, .notReached, .notReached, .notReached])
        #expect(rows.map(\.label) == ["Internet", "Tailscale name lookup", "Reaching the computer", "Hermes answered", "Signed in"])
        #expect(rows[1].value == "No answer")
        #expect(rows[2].value == nil)
        #expect(rows[1].accessibilityLabel == "Tailscale name lookup, failed, no answer")
        #expect(rows[3].accessibilityLabel == "Hermes answered, not reached")
    }

    @Test func whileRunningTheNextStepIsBeingChecked() {
        let rows = ProblemChecklist.rows(
            steps: [.network, .nameLookup, .connect, .answer],
            results: [.init(step: .network, outcome: .ok)],
            running: true, context: Self.local, tailnet: false)
        #expect(rows.map(\.state) == [.passed, .checking, .notReached, .notReached])
        #expect(rows[1].label == "Name lookup")
        #expect(rows[1].value == nil)
        #expect(rows[1].accessibilityLabel == "Name lookup, checking")
    }

    @Test func beforeTheReportTheAddressDecidesTheTailnetLabel() {
        let short = ProblemChecklist.rows(steps: [.nameLookup], results: [], running: true, context: Self.gateway)
        #expect(short.first?.label == "Tailscale name lookup")
        let local = ProblemChecklist.rows(steps: [.nameLookup], results: [], running: true, context: Self.local)
        #expect(local.first?.label == "Name lookup")
    }

    @Test func aFinishedRunWithNoResultsHasNothingChecking() {
        let rows = ProblemChecklist.rows(
            steps: [.network, .nameLookup], results: [], running: false, context: Self.gateway, tailnet: false)
        #expect(rows.map(\.state) == [.notReached, .notReached])
    }

    @Test func passedStepsNameThePortAndHermesVersion() {
        var context = Self.gateway
        context.version = "0.24"
        let rows = ProblemChecklist.rows(
            steps: [.connect, .answer, .signIn],
            results: [
                .init(step: .connect, outcome: .ok), .init(step: .answer, outcome: .ok),
                .init(step: .signIn, outcome: .failed(Problem.of(HermesError.unauthorized, in: context))),
            ],
            running: false, context: context, tailnet: false)
        #expect(rows.map(\.value) == ["Port 8642", "Hermes 0.24", "Not accepted"])
        #expect(rows[2].label == "Key")
    }

    @Test func aProblemImpliesTheRowsBeforeAnyCheckRuns() {
        let steps: [ConnectionCheck.Step] = [.network, .nameLookup, .connect, .answer]
        let refused = ProblemChecklist.rows(implying: Self.unreachable(.cannotConnect), steps: steps, context: Self.gateway)
        #expect(refused?.map(\.state) == [.passed, .passed, .failed, .notReached])
        #expect(refused?[2].value == "Refused")

        let denied = ProblemChecklist.rows(implying: Self.unreachable(.localNetworkDenied, in: Self.local), steps: steps, context: Self.local)
        #expect(denied?.first?.value == "Not allowed")

        // A rate limit isn't a step of the ladder, and TLS isn't a step of an http address.
        let rateLimited = Problem.of(HermesError.rateLimited, in: Self.gateway)
        #expect(ProblemChecklist.rows(implying: rateLimited, steps: steps, context: Self.gateway) == nil)
        #expect(ProblemChecklist.rows(implying: Self.unreachable(.tls), steps: steps, context: Self.gateway) == nil)
    }

    @Test func failedStepsSayWhatTheyFound() {
        #expect(ProblemChecklist.failedValue(Self.unreachable(.offline)) == "Offline")
        #expect(ProblemChecklist.failedValue(Self.unreachable(.wifiOff)) == "Off")
        #expect(ProblemChecklist.failedValue(Self.unreachable(.noRoute)) == "No route")
        #expect(ProblemChecklist.failedValue(Self.unreachable(.timedOut)) == "Timed out")
        #expect(ProblemChecklist.failedValue(Self.unreachable(.certificate(.untrusted))) == "Not trusted")
        #expect(ProblemChecklist.failedValue(Self.unreachable(.tls)) == "Failed")
        #expect(ProblemChecklist.failedValue(Problem.of(HermesError.missingAPIKey, in: Self.gateway)) == "No key")
    }

    // MARK: Look and buttons

    @Test func emphasisFollowsWhoCanFixIt() {
        #expect(Self.unreachable(.nameNotFound).emphasis == .error)
        #expect(Self.unreachable(.nameNotFound).symbol == "network.slash")
        #expect(Self.unreachable(.offline).emphasis == .caution)
        #expect(Self.unreachable(.localNetworkDenied).emphasis == .needsYou)
        #expect(Self.unreachable(.localNetworkDenied).symbol == "network")
        let key = Problem.of(HermesError.unauthorized, in: Self.gateway)
        #expect(key.emphasis == .needsYou)
        #expect(key.symbol == "key.fill")
        let refused = Problem.of(HermesError.requestTooLarge, in: Self.gateway)
        #expect(refused.emphasis == .refusal)
        #expect(refused.symbol == "hand.raised")
    }

    @Test func theFixingActionIsPrimaryAndCopyDetailsMovesToDetails() {
        let dns = Self.unreachable(.nameNotFound)
        #expect(dns.buttons.primary == .checkAgain)
        #expect(dns.buttons.secondary == [.editGateway])
        #expect(dns.checksAgain)

        let key = Problem.of(HermesError.unauthorized, in: Self.gateway)
        #expect(key.buttons.primary == .editGateway)
        #expect(key.buttons.secondary.isEmpty)
        #expect(!key.checksAgain)
    }
}
