import Foundation
import HermesPush
import Testing

@Suite("Share suggestions")
struct ShareSuggestionTests {
    private let gwA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    private let gwB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    private func gatewayBot(_ gateway: UUID, name: String, handle: String = "default", updatedAt: Date? = nil) -> ShareDestination {
        ShareDestination(gatewayID: gateway, gatewayName: name, kind: .gateway, title: name, botHandle: handle, updatedAt: updatedAt)
    }

    // MARK: - ShareSuggestionID

    @Test func idNamesGatewayAndLowercasedHandle() {
        #expect(ShareSuggestionID.conversation(gateway: gwA, handle: "Ada") == "\(gwA.uuidString)/ada")
        #expect(ShareSuggestionID.gatewayHandle(profileName: nil) == "default")
        #expect(ShareSuggestionID.gatewayHandle(profileName: "") == "default")
        #expect(ShareSuggestionID.gatewayHandle(profileName: "work") == "work")
        let parsed = ShareSuggestionID.parse("\(gwB.uuidString)/zoe")
        #expect(parsed?.gateway == gwB && parsed?.handle == "zoe")
        #expect(ShareSuggestionID.parse("inst-a/ada") == nil)
        #expect(ShareSuggestionID.parse("\(gwB.uuidString)/") == nil)
    }

    @Test func teamIDsAreRoomKeysUnderTheGateway() {
        #expect(ShareSuggestionID.roomKey("Launch-Crew") == "room/launch-crew")
        let id = ShareSuggestionID.room(gateway: gwA, roomID: "Launch-Crew")
        #expect(id == "\(gwA.uuidString)/room/launch-crew")
        let parsed = ShareSuggestionID.parse(id)
        #expect(parsed?.gateway == gwA && parsed?.handle == "room/launch-crew")
    }

    // MARK: - ShareCatalog

    @Test func gatewayPrefixKeepsSameHandleOnItsGateway() {
        let catalog = ShareCatalog(destinations: [gatewayBot(gwA, name: "Home"), gatewayBot(gwB, name: "Work")])
        let lowercased = "\(gwB.uuidString.lowercased())/default"
        #expect(catalog.suggestion(intentCustomIdentifier: lowercased)?.gatewayID == gwB)
        #expect(catalog.suggestion(intentCustomIdentifier: "\(gwA.uuidString)/default")?.gatewayID == gwA)
        // The conversation id names the Bot the same way when the person has no custom id.
        #expect(catalog.suggestion(conversationIdentifier: "\(gwB.uuidString)/default")?.gatewayID == gwB)
    }

    @Test func knownGatewayNeverFallsBackToAnotherGatewaysBot() {
        let ada = ShareDestination(
            gatewayID: gwA, gatewayName: "Home", kind: .bot(profile: "ada", sessionID: nil),
            title: "Ada", botHandle: "ada", supportsImages: false
        )
        let otherAda = ShareDestination(
            gatewayID: gwB, gatewayName: "Work", kind: .bot(profile: "ada", sessionID: nil),
            title: "Ada", botHandle: "ada"
        )
        let catalog = ShareCatalog(destinations: [ada, otherAda])
        // Home's Ada can't read photos: the suggestion picks nothing rather than Work's Ada.
        #expect(catalog.suggestion(for: .init(hasImages: true), intentCustomIdentifier: "\(gwA.uuidString)/ada") == nil)
        // A prefix no gateway here has still finds the Bot by its handle (older push donations).
        #expect(catalog.suggestion(intentCustomIdentifier: "unknown-install/ada") != nil)
    }

    @Test func removedGatewayNeverFallsBackToAnotherGatewaysBot() {
        let catalog = ShareCatalog(destinations: [gatewayBot(gwB, name: "Work")])
        let removed = UUID(uuidString: "00000000-0000-0000-0000-0000000000C0")!
        // Home is gone: its stale "default" suggestion picks nothing, not Work's "default".
        #expect(catalog.suggestion(intentHandle: "default", intentCustomIdentifier: "\(removed.uuidString)/default") == nil)
        #expect(catalog.suggestion(conversationIdentifier: "\(removed.uuidString)/default") == nil)
    }

    @Test func gatewayDestinationIsABotThatRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let gateway = gatewayBot(gwA, name: "Home", updatedAt: now)
        let chat = ShareDestination(
            gatewayID: gwB, gatewayName: "Work", kind: .chat(sessionKey: "s1"), title: "Notes",
            updatedAt: now.addingTimeInterval(-60)
        )
        let catalog = ShareCatalog(destinations: [chat, gateway], updatedAt: now)

        #expect(gateway.id == "\(gwA.uuidString)/gateway")
        #expect(gateway.isBot)
        #expect(catalog.bots().map(\.id) == [gateway.id])
        #expect(catalog.recentChats().map(\.id) == [chat.id])
        #expect(catalog.strip().first?.id == gateway.id)

        let decoded = try JSONDecoder().decode(ShareCatalog.self, from: JSONEncoder().encode(catalog))
        #expect(decoded == catalog)
    }

    // MARK: - ShareSuggestionLedger

    @Test func ledgerForgetsAGatewayOnlyOnceDeleted() {
        var ledger = ShareSuggestionLedger()
        ledger.record(gateway: gwA, handle: "Ada")
        ledger.record(gateway: gwA, handle: "ada")
        ledger.record(gateway: gwB, handle: "Bob")

        let groups = ledger.groups(gateway: gwA)
        #expect(groups == ["\(gwA.uuidString)/ada"])
        // Asking doesn't forget: a deletion that failed is asked for again.
        #expect(ledger.groups(gateway: gwA) == groups)

        ledger.remove(groups: groups)
        #expect(ledger.groups(gateway: gwA).isEmpty)
        #expect(ledger.groups(gateway: gwB) == ["\(gwB.uuidString)/bob"])
        #expect(ledger.gateways(notIn: [gwA]) == [gwB])
        #expect(ledger.gateways(notIn: [gwB]).isEmpty)
    }

    @Test func ledgerFindsBotsThatLeftTheRoster() throws {
        var ledger = ShareSuggestionLedger()
        ledger.record(gateway: gwA, handle: "ada")
        ledger.record(gateway: gwA, handle: "bob")

        #expect(ledger.missing(gateway: gwA, present: ["ADA"]) == ["\(gwA.uuidString)/bob"])
        ledger.remove(groups: ledger.missing(gateway: gwA, present: ["ADA"]))
        #expect(ledger.groups(gateway: gwA) == ["\(gwA.uuidString)/ada"])

        ledger.remove(groups: ledger.missing(gateway: gwA, present: []))
        #expect(ledger.handles[gwA.uuidString] == nil)

        ledger.record(gateway: gwB, handle: "zoe")
        let decoded = try JSONDecoder().decode(ShareSuggestionLedger.self, from: JSONEncoder().encode(ledger))
        #expect(decoded == ledger)
    }

    @Test func ledgerKeepsTeamsBesideBots() {
        var ledger = ShareSuggestionLedger()
        ledger.record(gateway: gwA, handle: "ada")
        ledger.record(gateway: gwA, handle: "room/launch-crew")

        #expect(ledger.keys(gateway: gwA) == ["ada", "room/launch-crew"])
        #expect(ledger.keys(gateway: gwB).isEmpty)
        #expect(ledger.missing(gateway: gwA, present: ["ada"]) == ["\(gwA.uuidString)/room/launch-crew"])
        #expect(ledger.missing(gateway: gwA, present: ["ada", "room/launch-crew"]).isEmpty)

        ledger.remove(groups: ["\(gwA.uuidString)/room/launch-crew"])
        #expect(ledger.keys(gateway: gwA) == ["ada"])
    }
}
