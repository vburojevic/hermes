import Foundation
import Testing
@testable import HermesKit

/// The bundled CHANGELOG.md read into builds, and which of them What's New shows after an update
/// (docs/onboarding.md §5).
@Suite("Changelog")
struct ChangelogTests {
    static let sample = """
    # Changelog

    Hermes is in **public beta**. Every build is version 1.0.

    ## 1.0 beta

    The first public beta, for iPhone, iPad and Mac.

    - **Chat with your own Hermes Agent**, with a live timeline of every search, command, file change
      and helper; steer it or queue a follow-up while it works.
    - **Approvals you can read**: every command shown exactly as it will run.

    ### Build 2612141507 (December 14, 2026)

    - **Inbox:** chats you open in the app stay under This App
    - **Talk:** a quiet sound while Hermes works
    - **Inbox:** filter Bots and answer simple Needs You requests
    - **Widgets:** a Bot widget for the Home Screen
    - Bot rows preview their Bot Chat

    ### Build 2612141102 (December 14, 2026)

    - **Mystery Area:** something the glyph list doesn't know

    ### Build 2612120704 (December 12, 2026)

    - **Push:** open incomplete approval previews in the app
    - **Group chats:** edit members mid-chat, view reply tools,
      track teammates, and discard stopped turns

    ### Build 2610202014 (October 20, 2026)

    - Fixes and polish.

    ### Private beta

    Everything that changed during the private beta, day by day.

    <details>
    <summary><b>October 20, 2026</b>: 2 changes</summary>

    - **Board:** a hermesapp://board link opens only one of the gateway's own projects
    - **Chat:** a routine delivered mid-turn no longer splits the turn in two

    </details>

    <details>
    <summary><b>October 14, 2026</b>: 1 change</summary>

    - Approval card fits the screen

    </details>
    """

    static var changelog: Changelog { Changelog.parse(sample) }

    @Test func readsTheVersionOverview() throws {
        let version = try #require(Self.changelog.versions.first)
        #expect(Self.changelog.versions.count == 1)
        #expect(version.title == "1.0 beta")
        #expect(version.intro == "The first public beta, for iPhone, iPad and Mac.")
        #expect(version.highlights.map(\.title) == ["Chat with your own Hermes Agent", "Approvals you can read"])
        #expect(version.highlights[0].detail
            == "A live timeline of every search, command, file change and helper; steer it or queue a follow-up while it works.")
        #expect(version.highlights[1].detail == "Every command shown exactly as it will run.")
    }

    @Test func readsBuildsNewestFirst() {
        let builds = Self.changelog.builds
        #expect(builds.map(\.number) == ["2612141507", "2612141102", "2612120704", "2610202014"])
        #expect(builds[0].date == "December 14, 2026")
        #expect(builds[0].version == "1.0 beta")
        #expect(builds[3].lines == [ChangelogLine(area: nil, text: "Fixes and polish.")])
        #expect(builds[3].groups.map(\.title) == ["Fixes and polish"])
        #expect(builds[3].groups.first?.symbol == Changelog.fallbackSymbol)
    }

    @Test func joinsWrappedLines() {
        let build = Self.changelog.builds[2]
        #expect(build.lines[1] == ChangelogLine(
            area: "Group chats",
            text: "Edit members mid-chat, view reply tools, track teammates, and discard stopped turns"))
    }

    @Test func aHighlightDetailReadsOnItsOwn() {
        #expect(Changelog.highlight("**Bots** (Hermes profiles) with their own faces")?.detail
            == "Hermes profiles with their own faces")
        #expect(Changelog.highlight("**Voice**: Talk (hands-free calls), voice messages")?.detail
            == "Talk (hands-free calls), voice messages")
        #expect(Changelog.highlight("**Settings → Setup** shows every feature's state")?.detail
            == "Shows every feature's state")
    }

    @Test func aHighlightTakesItsGlyphFromItsFirstWord() {
        #expect(Changelog.symbol(forHighlight: "Chat with your own Hermes Agent") == "bubble.left")
        #expect(Changelog.symbol(forHighlight: "Settings → Setup") == "checklist")
        #expect(Changelog.symbol(forHighlight: "Something else") == "sparkles")
    }

    @Test func spansDaysMonthsAndYears() {
        #expect(Changelog.span(["October 20, 2026", "October 14, 2026", "October 18, 2026"])
            == "October 14 to 20, 2026")
        #expect(Changelog.span(["October 2, 2026", "September 30, 2026"]) == "September 30 to October 2, 2026")
        #expect(Changelog.span(["January 1, 2027", "December 30, 2026"]) == "December 30, 2026 to January 1, 2027")
        #expect(Changelog.span(["October 14, 2026"]) == "October 14, 2026")
        #expect(Changelog.span([]) == "")
    }

    @Test func aLineUnderItsAreaStartsASentence() {
        #expect(Changelog.line("**Inbox:** chats you open").text == "Chats you open")
        #expect(Changelog.line("**Duo:** iPhone shows the Mac's chats").text == "iPhone shows the Mac's chats")
        #expect(Changelog.line("**Mac:** macOS menus").text == "macOS menus")
        #expect(Changelog.line("**Chat:** `/model` opens the picker").text == "`/model` opens the picker")
        #expect(Changelog.line("approval card fits").text == "approval card fits")
    }

    @Test func groupsLinesByAreaInTheOrderTheyFirstAppear() {
        let groups = Self.changelog.builds[0].groups
        #expect(groups.map(\.title) == ["Inbox", "Talk", "Widgets", "Bot rows preview their Bot Chat"])
        #expect(groups[0].lines == ["Chats you open in the app stay under This App",
                                    "Filter Bots and answer simple Needs You requests"])
        #expect(groups.map(\.symbol) == ["tray", "waveform", "widget.small", "wrench.and.screwdriver"])
        // A line with no area is its own group, with nothing under its title.
        #expect(groups[3].lines.isEmpty)
    }

    @Test func mapsAreasToGlyphsAndPlugins() {
        #expect(Changelog.symbol(forArea: "Group chats") == "person.3")
        #expect(Changelog.symbol(forArea: "bot mode") == "server.rack")
        #expect(Changelog.symbol(forArea: "Mystery Area") == "wrench.and.screwdriver")
        #expect(Changelog.plugin(forArea: "Widgets") == .widgets)
        #expect(Changelog.plugin(forArea: "Chat") == nil)
        #expect(Self.changelog.builds[0].groups.compactMap(\.plugin) == [.widgets])
    }

    @Test func readsThePrivateBetaByDay() throws {
        let version = try #require(Self.changelog.versions.first)
        #expect(version.privateBetaIntro == "Everything that changed during the private beta, day by day.")
        #expect(version.privateBeta.map(\.date) == ["October 20, 2026", "October 14, 2026"])
        #expect(version.privateBeta[0].groups.map(\.title) == ["Board", "Chat"])
        #expect(version.privateBeta[1].lines == [ChangelogLine(area: nil, text: "Approval card fits the screen")])
    }

    @Test func groupsBuildsByDayAndMonth() {
        let days = Self.changelog.days
        #expect(days.map(\.title) == ["December 14", "December 12", "October 20"])
        #expect(days[0].builds.map(\.number) == ["2612141507", "2612141102"])
        #expect(days.map(\.monthTitle) == ["December 2026", "December 2026", "October 2026"])
    }

    @Test func theRunningBuildIsTheNewestNotAfterIt() {
        let changelog = Self.changelog
        #expect(changelog.current(running: "2612141507")?.number == "2612141507")
        #expect(changelog.current(running: "2612131200")?.number == "2612120704")
        // A Debug build is "1": the newest build in the file.
        #expect(changelog.current(running: "1")?.number == "2612141507")
        #expect(changelog.current(running: "2609010000") == nil)
    }

    @Test func toleratesAFileWithoutBuilds() {
        #expect(Changelog.parse("").builds.isEmpty)
        #expect(Changelog.parse("# Changelog\n\nNothing yet.\n").versions.isEmpty)
        #expect(WhatsNewGate.decide(Changelog.parse(""), running: "1", lastSeen: nil,
                                    hasLegacySeen: true, hasGateways: true) == .nothing)
    }

    /// The file the app bundles reads whole: every build heading in it becomes a build.
    @Test func readsTheRepositoryChangelog() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("CHANGELOG.md")
        let text = try String(contentsOf: url, encoding: .utf8)
        let changelog = Changelog.parse(text)
        let headings = text.components(separatedBy: .newlines).filter { $0.hasPrefix("### Build ") }
        #expect(changelog.builds.count == headings.count)
        #expect(changelog.builds.allSatisfy { !$0.lines.isEmpty && !$0.date.isEmpty })
        #expect(changelog.versions.first?.highlights.isEmpty == false)
        #expect(changelog.versions.first?.privateBeta.isEmpty == false)
    }
}

@Suite("What's New gate")
struct WhatsNewGateTests {
    static var changelog: Changelog { ChangelogTests.changelog }

    @Test func aFirstInstallMarksTheBuildSeenAndShowsNothing() {
        #expect(WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: nil,
                                    hasLegacySeen: false, hasGateways: false) == .markSeen("2612141507"))
    }

    @Test func anUpgradeFromTheOldWhatsNewShowsTheNewestBuild() {
        let fromLegacy = WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: nil,
                                             hasLegacySeen: true, hasGateways: false)
        #expect(fromLegacy == .show([Self.changelog.builds[0]]))
        let withGateways = WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: nil,
                                               hasLegacySeen: false, hasGateways: true)
        #expect(withGateways == .show([Self.changelog.builds[0]]))
    }

    @Test func anUpdateShowsEveryBuildSinceTheLastSeenNewestFirst() {
        let decision = WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: "2610202014",
                                           hasLegacySeen: true, hasGateways: true)
        #expect(decision == .show(Array(Self.changelog.builds.prefix(3))))
    }

    @Test func buildsAfterTheRunningOneWaitForTheirOwnUpdate() {
        let decision = WhatsNewGate.decide(Self.changelog, running: "2612121000", lastSeen: "2610202014",
                                           hasLegacySeen: false, hasGateways: true)
        #expect(decision == .show([Self.changelog.builds[2]]))
    }

    @Test func nothingWhenTheRunningBuildWasSeen() {
        #expect(WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: "2612141507",
                                    hasLegacySeen: true, hasGateways: true) == .nothing)
        // Going back to an older build shows nothing either.
        #expect(WhatsNewGate.decide(Self.changelog, running: "2612120704", lastSeen: "2612141507",
                                    hasLegacySeen: true, hasGateways: true) == .nothing)
    }

    @Test func aLastSeenItCantReadShowsTheNewestOnly() {
        #expect(WhatsNewGate.decide(Self.changelog, running: "2612141507", lastSeen: "2026-10-plugins",
                                    hasLegacySeen: true, hasGateways: true) == .show([Self.changelog.builds[0]]))
    }

    @Test func aDebugBuildCountsAsTheNewest() {
        #expect(WhatsNewGate.decide(Self.changelog, running: "1", lastSeen: "2612120704",
                                    hasLegacySeen: true, hasGateways: true) == .show(Array(Self.changelog.builds.prefix(2))))
    }

    @Test func showsThreeBuildsInFullAndFoldsTheRest() {
        let split = WhatsNewGate.split(Self.changelog.builds)
        #expect(split.shown.map(\.number) == ["2612141507", "2612141102", "2612120704"])
        #expect(split.earlier.map(\.number) == ["2610202014"])
        #expect(WhatsNewGate.split(Array(Self.changelog.builds.prefix(1))).earlier.isEmpty)
    }
}
