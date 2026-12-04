import Foundation
@testable import HermesKit
import Testing

/// Whether a gateway runs group chats and what each roster poll reads for them
/// (`docs/bots-groups-skills.md` §2): a check that fails is no answer, so group chats never go
/// missing from the chat list because one read failed.
@Suite("Group rooms availability")
struct GroupRoomsAvailabilityTests {
    static let room = GroupRoom(id: "launch-1a2b3c", name: "Launch", members: [])
    static let other = GroupRoom(id: "ops-4d5e6f", name: "Ops", members: [])

    /// A busy gateway's handler error (tui_gateway/rpc_dispatch.py).
    static let busy = GatewayRPCError(code: -32000, message: "handler error: database is locked")
    /// An older Hermes without `groups.*` (tui_gateway/rpc_dispatch.py, `unknown_method_message`).
    static let unknownMethod = GatewayRPCError(code: -32601, message: "unknown method: groups.capabilities")

    /// A gateway's answers, as `GroupRooms.refresh` meets them: a nil list is a read that failed.
    struct Gateway {
        var capabilities: Result<JSONValue, GatewayRPCError> = .success(.object(["driver": .bool(true)]))
        var list: [GroupRoom]? = [GroupRoomsAvailabilityTests.room]
        var asked: [String] = []
    }

    /// One roster poll's group reads, in the order `GroupRooms.refresh` makes them.
    static func poll(_ availability: inout GroupRoomsAvailability, _ gateway: inout Gateway, shown: [GroupRoom]) -> [GroupRoom] {
        if availability.asksCapabilities {
            gateway.asked.append("groups.capabilities")
            availability.capabilitiesRead(gateway.capabilities.mapError { $0 as any Error })
        }
        guard availability.readsList else { return availability.rooms(shown: shown, listed: nil) }
        gateway.asked.append("groups.list")
        return availability.rooms(shown: shown, listed: gateway.list)
    }

    @Test("A check that fails is asked again on the next poll, and group chats show once it answers")
    func failedCheckIsAskedAgain() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway(capabilities: .failure(Self.busy), list: nil)
        var shown = Self.poll(&availability, &gateway, shown: [])
        #expect(shown.isEmpty)
        #expect(availability.driver == nil)
        #expect(availability.asksCapabilities)

        gateway = Gateway()
        shown = Self.poll(&availability, &gateway, shown: shown)
        #expect(gateway.asked == ["groups.capabilities", "groups.list"])
        #expect(shown == [Self.room])
        #expect(availability.isAvailable)
        #expect(availability.driver == true)
    }

    @Test("While the check fails, the list is still read and its rooms show")
    func listIsReadWhileCheckFails() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway(capabilities: .failure(Self.busy))
        let shown = Self.poll(&availability, &gateway, shown: [])
        #expect(gateway.asked == ["groups.capabilities", "groups.list"])
        #expect(shown == [Self.room])
        #expect(!availability.isAvailable)
        #expect(availability.driver == nil)
    }

    @Test("A list read that fails keeps the group chats already shown")
    func failedListKeepsRooms() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway()
        var shown = Self.poll(&availability, &gateway, shown: [])
        #expect(shown == [Self.room])

        gateway = Gateway(list: nil)
        shown = Self.poll(&availability, &gateway, shown: shown)
        #expect(gateway.asked == ["groups.list"])
        #expect(shown == [Self.room])

        gateway = Gateway(list: [Self.other])
        shown = Self.poll(&availability, &gateway, shown: shown)
        #expect(shown == [Self.other])
    }

    @Test("A gateway that says it runs no rooms shows none and isn't asked on every poll")
    func noDriverIsNotAskedAgain() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway(capabilities: .success(.object(["driver": .bool(false)])))
        var shown = Self.poll(&availability, &gateway, shown: [])
        #expect(gateway.asked == ["groups.capabilities"])
        #expect(shown.isEmpty)
        #expect(availability.driver == false)

        for _ in 0..<3 {
            gateway.asked = []
            shown = Self.poll(&availability, &gateway, shown: shown)
            #expect(gateway.asked.isEmpty)
            #expect(shown.isEmpty)
        }
    }

    @Test("An older Hermes without group chats is an answer: no rooms, and not asked on every poll")
    func unknownMethodIsAnAnswer() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway(capabilities: .failure(Self.unknownMethod), list: nil)
        var shown = Self.poll(&availability, &gateway, shown: [])
        #expect(gateway.asked == ["groups.capabilities"])
        #expect(shown.isEmpty)
        #expect(availability.driver == false)
        #expect(availability.hermesMissing)

        for _ in 0..<3 {
            gateway.asked = []
            shown = Self.poll(&availability, &gateway, shown: shown)
            #expect(gateway.asked.isEmpty)
        }

        // Updating Hermes restarts it, so Bot Mode connects again and asks.
        availability.connected()
        gateway = Gateway()
        shown = Self.poll(&availability, &gateway, shown: shown)
        #expect(shown == [Self.room])
        #expect(!availability.hermesMissing)
    }

    @Test("An answer without a driver reads as no rooms")
    func answerWithoutDriver() {
        var availability = GroupRoomsAvailability()
        availability.capabilitiesRead(.success(.object(["protocol_version": .number(2)])))
        #expect(availability.driver == false)
        #expect(!availability.asksCapabilities)
    }

    @Test("Bot Mode connecting again asks again, and keeps the last answer until the gateway gives one")
    func connectedAsksAgain() {
        var availability = GroupRoomsAvailability()
        var gateway = Gateway(capabilities: .success(.object(["driver": .bool(false)])))
        _ = Self.poll(&availability, &gateway, shown: [])

        availability.connected()
        #expect(availability.asksCapabilities)
        gateway = Gateway(capabilities: .failure(Self.busy))
        var shown = Self.poll(&availability, &gateway, shown: [])
        #expect(availability.driver == false)
        #expect(gateway.asked == ["groups.capabilities"])
        #expect(shown.isEmpty)

        gateway = Gateway()
        shown = Self.poll(&availability, &gateway, shown: shown)
        #expect(availability.isAvailable)
        #expect(shown == [Self.room])
        #expect(!availability.asksCapabilities)
    }
}
