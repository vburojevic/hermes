import Foundation
import HermesKit
import Testing

/// "Message <Bot>" Home Screen quick actions (`docs/bots-groups-skills.md` §1.1). The system keeps
/// them after the app quits, so a tap can name a Bot or gateway that is gone; it must never open
/// another Bot.
@Suite("Bot message shortcut")
struct BotMessageShortcutTests {
    private let home = UUID(uuidString: "6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B")!
    private let office = UUID(uuidString: "0A1B2C3D-4E5F-4061-8728-394A5B6C7D8E")!

    private func source(_ id: UUID, _ name: String, _ bots: [String]) -> BotMessageShortcut.Source {
        .init(gatewayID: id, gatewayName: name, bots: bots.map { (profile: $0, title: $0.capitalized) })
    }

    @Test("One gateway's Bots in roster order, no subtitle, up to the Home Screen's four")
    func oneGateway() {
        let items = BotMessageShortcut.items(from: [source(home, "Home", ["default", "researcher", "coder", "writer", "editor"])])
        #expect(items.map(\.profile) == ["default", "researcher", "coder", "writer"])
        #expect(items.allSatisfy { $0.gatewayID == home && $0.subtitle == nil })
        #expect(items[1].title == "Researcher")
    }

    @Test("Across gateways the one used last fills first, and each item names its gateway")
    func severalGateways() {
        let items = BotMessageShortcut.items(from: [source(office, "Office", ["default", "coder"]), source(home, "Home", ["default", "researcher", "writer"])])
        #expect(items.map(\.profile) == ["default", "coder", "default", "researcher"])
        #expect(items.map(\.subtitle) == ["Office", "Office", "Home", "Home"])
    }

    @Test("A gateway with no Bots adds nothing, and doesn't make the others carry subtitles")
    func emptyGateway() {
        let items = BotMessageShortcut.items(from: [source(office, "Office", []), source(home, "Home", ["default"])])
        #expect(items.map(\.profile) == ["default"])
        #expect(items[0].subtitle == nil)
    }

    @Test("A tapped item reads back as the Bot it was published for")
    func roundTrip() {
        let item = BotMessageShortcut(gatewayID: home, profile: "researcher", title: "Research Buddy")
        #expect(BotMessageShortcut.Target(type: BotMessageShortcut.type, userInfo: item.userInfo)
            == .init(gatewayID: home, profile: "researcher"))
    }

    @Test("Another type, a bad gateway or no Bot is no target", arguments: [
        ("other.type", ["gateway": "6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B", "profile": "researcher"]),
        (BotMessageShortcut.type, ["gateway": "not-a-uuid", "profile": "researcher"]),
        (BotMessageShortcut.type, ["gateway": "6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B", "profile": ""]),
        (BotMessageShortcut.type, ["gateway": "6F1D2C3B-4A59-4E8F-9A1B-2C3D4E5F6A7B"]),
        (BotMessageShortcut.type, [:]),
    ])
    func rejects(type: String, userInfo: [String: String]) {
        #expect(BotMessageShortcut.Target(type: type, userInfo: userInfo) == nil)
    }

    private func route(
        _ profile: String = "researcher", exists: Bool = true, window: UUID?, bots: [String]?, live: Bool,
        gaveUp: Bool = false
    ) -> BotMessageShortcut.Route {
        BotMessageShortcut.route(.init(gatewayID: home, profile: profile), gatewayExists: exists,
                                 windowGatewayID: window, bots: bots, isLive: live, gaveUpWaiting: gaveUp)
    }

    @Test("A window on another gateway switches only once the Bot is known to be there")
    func switchesGateway() {
        #expect(route(window: office, bots: ["researcher"], live: true) == .switchGateway(home))
        #expect(route(window: nil, bots: ["researcher"], live: true) == .switchGateway(home))
        #expect(route(window: office, bots: ["researcher"], live: false) == .wait)
        #expect(route(window: office, bots: nil, live: false) == .wait)
        #expect(route(window: office, bots: ["researcher"], live: false, gaveUp: true) == .switchGateway(home))
    }

    @Test("A window on another gateway stays put when the Bot is gone, so it never shows another Bot's chat")
    func staleBotOnAnotherGateway() {
        #expect(route(window: office, bots: ["default"], live: true) == .unavailable)
        #expect(route(window: office, bots: ["default"], live: false, gaveUp: true) == .unavailable)
        #expect(route(window: office, bots: nil, live: false, gaveUp: true) == .unavailable)
    }

    @Test("A removed gateway opens nothing")
    func removedGateway() {
        #expect(route(exists: false, window: home, bots: ["researcher"], live: true) == .unavailable)
    }

    @Test("The Bot on the gateway's own list opens")
    func opens() {
        #expect(route(window: home, bots: ["default", "researcher"], live: true) == .open("researcher"))
    }

    @Test("A Bot missing from the gateway's list opens nothing, never another Bot")
    func staleBot() {
        #expect(route("gone", window: home, bots: ["default", "researcher"], live: true) == .unavailable)
    }

    @Test("While only the device's copy is known it waits, then decides on that copy")
    func waitsForTheGateway() {
        #expect(route(window: home, bots: ["researcher"], live: false) == .wait)
        #expect(route(window: home, bots: nil, live: false) == .wait)
        #expect(route(window: home, bots: ["researcher"], live: false, gaveUp: true) == .open("researcher"))
        #expect(route("gone", window: home, bots: ["researcher"], live: false, gaveUp: true) == .unavailable)
        #expect(route(window: home, bots: nil, live: false, gaveUp: true) == .unavailable)
    }
}
