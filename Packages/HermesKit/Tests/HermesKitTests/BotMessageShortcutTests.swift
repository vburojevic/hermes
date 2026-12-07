import Foundation
import Testing
@testable import HermesKit

struct BotMessageShortcutTests {
    private let gateway = UUID()
    private let otherGateway = UUID()
    private let research = BotProfile(json: .object(["name": .string("researcher"), "display_name": .string("Research Buddy")]))
    private let writer = BotProfile(json: .object(["name": .string("writer"), "display_name": .string("Ada")]))

    @Test func menuFollowsTheRoster() {
        let original = BotMessageShortcut.items(gatewayID: gateway, profiles: [research, writer])
        #expect(original.map(\.title) == ["Research Buddy", "Ada"])
        #expect(original.map(\.target.profile) == ["researcher", "writer"])
        #expect(BotMessageShortcut.items(gatewayID: gateway, profiles: [writer]) == Array(original.dropFirst()))
        #expect(BotMessageShortcut.items(gatewayID: gateway, profiles: []).isEmpty)
        #expect(BotMessageShortcut.items(gatewayID: otherGateway, profiles: [writer]).first?.target != original.last?.target)
    }

    @Test func opensOnlyTheExactProfileOnItsGateway() throws {
        let target = try #require(BotMessageShortcut.Target(gatewayID: gateway.uuidString, profile: "researcher"))
        #expect(target.route(windowGatewayID: otherGateway, profiles: [research]) == .switchGateway(gateway))
        #expect(target.route(windowGatewayID: gateway, profiles: nil) == nil)
        #expect(target.route(windowGatewayID: gateway, profiles: [writer]) == .unavailable)
        #expect(target.route(windowGatewayID: gateway, profiles: [writer, research]) == .open("researcher"))
    }

    @Test func rejectsMalformedTargets() {
        #expect(BotMessageShortcut.Target(gatewayID: "not a UUID", profile: "researcher") == nil)
        #expect(BotMessageShortcut.Target(gatewayID: gateway.uuidString, profile: nil) == nil)
        #expect(BotMessageShortcut.Target(gatewayID: gateway.uuidString, profile: "") == nil)
    }
}
