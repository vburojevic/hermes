import Foundation
import Testing
@testable import HermesKit

@Suite("Bots roster sections")
struct BotRosterSectionsTests {
    /// A shown Bot as the roster lists it: a name, and its section as Desktop stamps it.
    private struct Bot: Equatable {
        let name: String
        let meta: BotMeta

        init(_ name: String, section: String? = nil, named: String? = nil) {
            self.name = name
            var raw: [String: JSONValue] = [:]
            if let section { raw["sectionId"] = .string(section) }
            if let named { raw["sectionName"] = .string(named) }
            meta = BotMeta(raw: raw)
        }
    }

    /// Hermes in Home, Ada and Ops in Work, Research Buddy in Research and Scout in none, in
    /// `profiles.list` order (Hermes first, then by profile name): the design's roster.
    private let listing = [
        Bot("default", section: "s-home", named: "Home"),
        Bot("ada", section: "s-work", named: "Work"),
        Bot("ops", section: "s-work", named: "Work"),
        Bot("researcher", section: "s-research", named: "Research"),
        Bot("scout"),
    ]

    private func sections(_ bots: [Bot]) -> RosterSections {
        RosterSections(listing: bots.map(\.meta))
    }

    private func layout(_ sections: RosterSections, rooms: [String] = [], bots: [Bot]) -> [(RosterSection, [String])] {
        sections.groups(rooms: rooms, bots: bots, meta: \.meta).map { ($0.section, $0.rooms + $0.bots.map(\.name)) }
    }

    @Test func decodesTheSectionFromUIMeta() throws {
        let bot = BotProfile(json: try #require(JSONValue.parse("""
        {"name":"ops","ui_meta":{"hermes-bots":{"title":"Ops","sectionId":"s-work","sectionName":" Work "}}}
        """)))
        #expect(bot.meta.sectionID == "s-work")
        #expect(bot.meta.sectionName == "Work")

        let plain = BotProfile(json: try #require(JSONValue.parse(#"{"name":"scout","ui_meta":{}}"#)))
        #expect(plain.meta.sectionID == nil)
        #expect(plain.meta.sectionName == nil)
        let blank = BotMeta(raw: ["sectionId": .string("  "), "sectionName": .string("")])
        #expect(blank.sectionID == nil)
        #expect(blank.sectionName == nil)
    }

    @Test func sectionsComeInTheOrderTheirFirstBotIsListed() {
        let sections = sections(listing)
        #expect(sections.named.map(\.name) == ["Home", "Work", "Research"])

        // Rows keep the roster's own order (pinned, row time, title) inside each section.
        let ordered = [Bot("ops", section: "s-work", named: "Work"), Bot("scout"), listing[3], listing[0], listing[1]]
        let groups = layout(sections, rooms: ["Launch crew"], bots: ordered)
        #expect(groups.map { $0.0 } == [
            .groupChats,
            .named(id: "s-home", name: "Home"),
            .named(id: "s-work", name: "Work"),
            .named(id: "s-research", name: "Research"),
            .other,
        ])
        #expect(groups.map { $0.1 } == [["Launch crew"], ["default"], ["ops", "ada"], ["researcher"], ["scout"]])
    }

    @Test func theFirstNameSeenNamesTheSection() {
        let sections = sections([
            Bot("ada", section: "s-work"),
            Bot("ops", section: "s-work", named: "Work"),
            Bot("zed", section: "s-work", named: "Job"),
        ])
        #expect(sections.named == [RosterSections.Named(id: "s-work", name: "Work")])
        #expect(sections.section(for: Bot("ada", section: "s-work").meta) == .named(id: "s-work", name: "Work"))
    }

    @Test func aSectionWithoutANameFallsToTheOtherBots() {
        let sections = sections([Bot("ada", section: "s-work", named: "Work"), Bot("ops", section: "s-lost")])
        let groups = layout(sections, bots: [Bot("ada", section: "s-work", named: "Work"), Bot("ops", section: "s-lost")])
        #expect(groups.map { $0.0 } == [.named(id: "s-work", name: "Work"), .other])
        #expect(groups.map { $0.1 } == [["ada"], ["ops"]])
    }

    @Test func noSectionsKeepsOneFlatList() {
        let bots = [Bot("default"), Bot("ada"), Bot("ops", section: "s-lost")]
        let sections = sections(bots)
        #expect(sections.isFlat)
        let groups = layout(sections, rooms: ["Launch crew"], bots: bots)
        #expect(groups.map { $0.0 } == [.yourBots])
        #expect(groups.map { $0.1 } == [["Launch crew", "default", "ada", "ops"]])
        #expect(layout(sections, bots: []).isEmpty)
        #expect(!RosterSection.yourBots.folds)
    }

    @Test func aHeadingShowsOnlyWithRows() {
        let groups = layout(sections(listing), bots: [listing[1], listing[3]])
        #expect(groups.map { $0.0 } == [.named(id: "s-work", name: "Work"), .named(id: "s-research", name: "Research")])
    }

    @Test func aSearchOrFilterNarrowsSectionsAndOpensThem() {
        // The layout is decided on the whole list, so headings don't come and go while typing.
        let sections = sections(listing)
        let matches = [listing[2]] // "ops", say, or the Bots that need you
        let groups = sections.groups(rooms: [String](), bots: matches, meta: \.meta)
        #expect(groups.map(\.section) == [.named(id: "s-work", name: "Work")])
        #expect(groups.first?.count == 1)

        var folds = RosterFolds()
        folds.toggle(.named(id: "s-work", name: "Work"))
        #expect(folds.isFolded(.named(id: "s-work", name: "Work"), narrowed: false))
        #expect(!folds.isFolded(.named(id: "s-work", name: "Work"), narrowed: true))
        // A renamed section keeps its fold: it's remembered by id.
        #expect(folds.isFolded(.named(id: "s-work", name: "Office"), narrowed: false))
        folds.setFolded(.yourBots, true)
        #expect(!folds.isFolded(.yourBots, narrowed: false))
        #expect(folds.folded == ["section:s-work"])
    }

    @Test func aFilterOpensFoldedSectionsAndKeepsTheirHeadings() {
        let work = RosterSection.named(id: "s-work", name: "Work")
        var folds = RosterFolds()
        folds.setFolded(work, true)
        #expect(folds.isFolded(work, query: "", filter: .all))
        for filter in InboxFilter.allCases where filter != .all {
            #expect(!folds.isFolded(work, query: "", filter: filter))
        }
        #expect(!folds.isFolded(work, query: "ops", filter: .all))

        // Under Needs You only Ops matches: Work keeps its heading, the rest go, and the layout
        // stays sectioned because it is decided on the whole roster.
        let sections = sections(listing)
        let groups = layout(sections, rooms: [], bots: [listing[2]])
        #expect(!sections.isFlat)
        #expect(groups.map { $0.0 } == [work])
        #expect(groups.map { $0.1 } == [["ops"]])
        // Nothing matches: no headings at all, so the filter's empty state shows alone.
        #expect(layout(sections, bots: []).isEmpty)
    }

    @Test func foldedRollup() {
        typealias Row = RosterRollup.Row
        // Ops waits for an approval: the hand alone.
        let work = RosterRollup([Row(needsYou: false, badge: .none, muted: false), Row(needsYou: true, badge: .none, muted: false)])
        #expect(work.needsYou && work.unread == 0)
        // Two unread messages: the number alone.
        let research = RosterRollup([Row(needsYou: false, badge: .count(2), muted: false)])
        #expect(!research.needsYou && research.unread == 2)
        // Muted rows add no number but still raise the hand; a row marked unread counts as one.
        let mixed = RosterRollup([
            Row(needsYou: true, badge: .count(5), muted: true),
            Row(needsYou: false, badge: .dot, muted: false),
            Row(needsYou: false, badge: .count(2), muted: false),
        ])
        #expect(mixed.needsYou && mixed.unread == 3)
        #expect(RosterRollup([Row(needsYou: false, badge: .count(4), muted: true)]).isEmpty)
        #expect(RosterRollup([]).isEmpty)
    }
}
