import Foundation
import Testing
@testable import HermesKit

@Suite("Skills page list")
struct SkillCatalogTests {
    let home = URL(string: "http://127.0.0.1:18642")!
    let other = URL(string: "http://127.0.0.1:18643")!
    let context = Problem.Context(host: "127.0.0.1", port: 18642, name: "Home", device: .mac)
    var timedOut: Problem { Problem.skillsList(HermesError.unreachable(host: "127.0.0.1", reason: .timedOut), in: context) }

    @Test func readsOncePerAddress() {
        var catalog = SkillCatalog()
        #expect(catalog.needsLoad(from: home, isOnline: true))
        #expect(catalog.isWaiting(for: home))
        catalog.received([Skill(name: "github-pr")], from: home)
        // Skills opened again, or the gateway reconnecting, keeps what it read.
        #expect(!catalog.needsLoad(from: home, isOnline: true))
        #expect(!catalog.isWaiting(for: home))
        // A new address for the same workspace reads its own list.
        #expect(catalog.needsLoad(from: other, isOnline: true))
        #expect(catalog.isWaiting(for: other))
    }

    @Test func waitsForTheGatewayToComeOnline() {
        let catalog = SkillCatalog()
        #expect(!catalog.needsLoad(from: home, isOnline: false))
        #expect(catalog.needsLoad(from: home, isOnline: true))
    }

    @Test func readsAgainAfterAFailure() {
        var catalog = SkillCatalog()
        catalog.received([Skill(name: "github-pr")], from: home)
        catalog.failed(timedOut, in: context, from: home)
        // The list already shown stays; the next open asks again.
        #expect(catalog.skills.map(\.name) == ["github-pr"])
        #expect(catalog.needsLoad(from: home, isOnline: true))
        catalog.failed(timedOut, in: context, from: other)
        #expect(catalog.skills.isEmpty)
        catalog.received([Skill(name: "arxiv")], from: other)
        #expect(catalog.failure == nil)
        #expect(!catalog.needsLoad(from: other, isOnline: true))
    }

    @Test func readsAgainAfterATurnWritesASkill() {
        var catalog = SkillCatalog()
        catalog.received([Skill(name: "github-pr")], from: home)
        catalog.markStale()
        // The list stays on screen while it is read again, and only online.
        #expect(catalog.needsLoad(from: home, isOnline: true))
        #expect(!catalog.needsLoad(from: home, isOnline: false))
        #expect(!catalog.isWaiting(for: home))
        #expect(catalog.skills.map(\.name) == ["github-pr"])
        catalog.received([Skill(name: "github-pr"), Skill(name: "app-store-listing")], from: home)
        #expect(!catalog.needsLoad(from: home, isOnline: true))
    }

    @Test func showsPlaceholdersUntilTheFirstAnswer() {
        var catalog = SkillCatalog()
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: false) == .placeholders)
        #expect(catalog.shown(for: home, isLoading: true, isUnreachable: false) == .placeholders)
        catalog.received([], from: home)
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: false) == .empty)
        // Pull to refresh on an empty list shows placeholders while it asks.
        #expect(catalog.shown(for: home, isLoading: true, isUnreachable: false) == .placeholders)
        catalog.received([Skill(name: "github-pr")], from: home)
        #expect(catalog.shown(for: home, isLoading: true, isUnreachable: false) == .list)
        // Another address has read nothing yet.
        #expect(catalog.shown(for: other, isLoading: false, isUnreachable: false) == .placeholders)
    }

    @Test func saysWhyThereAreNoSkills() {
        var catalog = SkillCatalog()
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: true) == .offline)
        catalog.failed(timedOut, in: context, from: home)
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: false) == .failed(timedOut, context))
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: true) == .offline)
        // A list read before the failure stays, also while the gateway is away.
        catalog.received([Skill(name: "arxiv")], from: home)
        catalog.failed(timedOut, in: context, from: home)
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: false) == .list)
        #expect(catalog.shown(for: home, isLoading: false, isUnreachable: true) == .list)
    }

    @Test func groupsByCategoryAndFilters() {
        var catalog = SkillCatalog()
        catalog.received([
            Skill(name: "xcode", description: "Builds apps", category: "software-development"),
            Skill(name: "arxiv", description: "Reads papers", category: "research"),
            Skill(name: "notes"),
            Skill(name: "github-pr", description: "Opens pull requests", category: "software-development"),
        ], from: home)
        let groups = catalog.groups(matching: "", generalTitle: "General")
        #expect(groups.map(\.title) == ["General", "Research", "Software Development"])
        #expect(groups.last?.skills.map(\.name) == ["github-pr", "xcode"])
        #expect(catalog.groups(matching: "papers", generalTitle: "General").map(\.title) == ["Research"])
        #expect(catalog.groups(matching: "nothing", generalTitle: "General").isEmpty)
    }

    // MARK: Turning skills on and off

    @Test func theGatewaysListStillDecodes() throws {
        // `/v1/skills` sends no switches: every skill it lists is on.
        let data = Data(#"{"object":"list","data":[{"name":"arxiv","description":"Reads papers","category":"research"}]}"#.utf8)
        let skills = try JSONDecoder().decode(ListEnvelope<Skill>.self, from: data).data
        #expect(skills.map(\.name) == ["arxiv"])
        #expect(skills.first?.enabled == nil)
        #expect(skills.first?.isEnabled == true)
        #expect(skills.first?.locked == nil)
    }

    @Test func switchesWorkOnlyOnBotModesList() {
        var catalog = SkillCatalog()
        catalog.received([Skill(name: "arxiv")], from: home)
        #expect(!catalog.canToggle)
        let changed1 = catalog.setEnabled(false, for: "arxiv")
        #expect(!changed1)
        #expect(catalog.skills.first?.isEnabled == true)

        catalog.received([Skill(name: "arxiv", enabled: true)], from: home, canToggle: true)
        #expect(catalog.canToggle)
        let changed2 = catalog.setEnabled(true, for: "arxiv")
        #expect(!changed2)
        let changed3 = catalog.setEnabled(false, for: "nothing")
        #expect(!changed3)
        let changed4 = catalog.setEnabled(false, for: "arxiv")
        #expect(changed4)
        #expect(catalog.skills.first?.isEnabled == false)
        catalog.toggleSaved("arxiv", enabled: false)
        #expect(catalog.skills.first?.isEnabled == false)
        #expect(catalog.toggleFailure == nil)
    }

    @Test func aSwitchThatDidntSaveGoesBack() {
        var catalog = SkillCatalog()
        catalog.received([Skill(name: "arxiv", enabled: true), Skill(name: "blogwatcher", enabled: false)], from: home, canToggle: true)
        let changed5 = catalog.setEnabled(false, for: "arxiv")
        #expect(changed5)
        let problem = Problem.skillToggle(HermesError.unreachable(host: "127.0.0.1", reason: .timedOut), skill: "arxiv", enabled: false, in: context)
        catalog.toggleFailed("arxiv", enabled: false, problem: problem, in: context)
        #expect(catalog.skills.map(\.isEnabled) == [true, false])
        #expect(catalog.toggleFailure?.skill == "arxiv")
        #expect(catalog.toggleFailure?.enabled == false)
        #expect(problem.id == "skill.toggle")
        #expect(problem.headline == "Couldn't turn off arxiv")
        #expect(problem.cause?.hasSuffix("It's still on.") == true)
        #expect(problem.actions.contains(.tryAgain))
        // Try Again, another switch or a new list clears the banner.
        let changed6 = catalog.setEnabled(true, for: "blogwatcher")
        #expect(changed6)
        #expect(catalog.toggleFailure == nil)
        catalog.toggleFailed("blogwatcher", enabled: true, problem: problem, in: context)
        #expect(catalog.skills.map(\.isEnabled) == [true, false])
        catalog.dismissToggleFailure()
        #expect(catalog.toggleFailure == nil)
    }

    @Test func readsBotModeFirst() async {
        let read = await SkillCatalog.read(
            botMode: { [Skill(name: "arxiv", enabled: true), Skill(name: "blogwatcher", enabled: false)] },
            gateway: { throw HermesError.server(status: 500, code: nil, message: "Failed to enumerate skills") }
        )
        guard case .listed(let skills, let canToggle) = read else { Issue.record("Didn't list"); return }
        #expect(skills.map(\.name) == ["arxiv", "blogwatcher"])
        #expect(canToggle)
    }

    @Test func fallsBackToTheGatewaysListWithoutSwitches() async {
        let read = await SkillCatalog.read(
            botMode: { throw BackendClient.Failure.http(502, nil) },
            gateway: { [Skill(name: "arxiv")] }
        )
        guard case .listed(let skills, let canToggle) = read else { Issue.record("Didn't fall back"); return }
        #expect(skills.map(\.name) == ["arxiv"])
        #expect(!canToggle)
    }

    @Test func bothFailingShowsBotModesError() async {
        let read = await SkillCatalog.read(
            botMode: { throw BackendClient.Failure.signInRequired },
            gateway: { throw HermesError.server(status: 500, code: nil, message: "Failed to enumerate skills") }
        )
        guard case .failed(let error, let gatewayOnly) = read else { Issue.record("Listed"); return }
        #expect(error as? BackendClient.Failure == .signInRequired)
        #expect(!gatewayOnly)
    }

    @Test func anOlderHermesWithoutBotModeOffersToLinkIt() async {
        let read = await SkillCatalog.read(
            botMode: nil,
            gateway: { throw HermesError.server(status: 500, code: nil, message: "Failed to enumerate skills") }
        )
        guard case .failed(let error, let gatewayOnly) = read else { Issue.record("Listed"); return }
        #expect(gatewayOnly)
        let problem = Problem.skillsList(error, gatewayOnly: gatewayOnly, in: context)
        #expect(problem.id == "skill.listOld")
        #expect(problem.headline == "Couldn't list skills")
        #expect(problem.cause == "Home runs a Hermes older than 0.23.6, which can't list skills on its own. Link Bot Mode, or update Hermes and try again.")
        #expect(problem.actions.prefix(2) == [.linkBotMode, .tryAgain])
        // With Bot Mode linked, or another failure, it's the usual row.
        #expect(Problem.skillsList(error, gatewayOnly: false, in: context).id == "skill.list")
        #expect(Problem.skillsList(HermesError.unreachable(host: "127.0.0.1", reason: .timedOut), gatewayOnly: true, in: context).id == "skill.list")
    }
}
