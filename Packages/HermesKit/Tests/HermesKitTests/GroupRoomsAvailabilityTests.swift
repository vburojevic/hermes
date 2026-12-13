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

/// Manage Members, Discard and what an older Hermes leaves out (`docs/bots-groups-skills.md` §2).
@Suite("Group members and stopped turns")
struct GroupMembersTests {
    static func bot(_ name: String, title: String) throws -> BotProfile {
        BotProfile(json: try #require(JSONValue.parse(#"{"name":"\#(name)","display_name":"\#(title)"}"#)))
    }

    static func member(_ id: String, peer: Bool = false) -> GroupRoom.Member {
        GroupRoom.Member(memberID: id, profile: id, handle: id, displayName: id.capitalized,
                         target: peer ? .object(["kind": .string("peer"), "gateway_id": .string("gw-2")]) : nil)
    }

    static func bots() throws -> [BotProfile] {
        try [bot("writer", title: "Writer"), bot("ops", title: "Ops"), bot("scout", title: "Scout"),
             bot("research", title: "Research"), bot("design", title: "Design"), bot("qa", title: "QA"),
             bot("sales", title: "Sales")]
    }

    static let room = GroupRoom(id: "launch-1a2b3c", name: "Launch", members: [member("writer"), member("ops")], revision: 4)

    static func row(_ edit: MembersEdit, _ id: String) throws -> MembersEdit.Row {
        try #require(edit.rows.first { $0.id == id })
    }

    @Test("Members change only where Hermes lists groups.members.update and says which Bots it can seat")
    func membersUpdateNeedsBothFacts() throws {
        var availability = GroupRoomsAvailability()
        availability.capabilitiesRead(.success(try #require(JSONValue.parse(#"{"driver":true,"methods":["groups.members.update","groups.discard"]}"#))))
        #expect(!availability.offersMembersUpdate)
        availability.capabilitiesRead(.success(try #require(JSONValue.parse(#"{"driver":true,"methods":["groups.members.update"],"seatable_profiles":["writer"]}"#))))
        #expect(availability.offersMembersUpdate)
        #expect(availability.seatableProfiles == ["writer"])
        availability.capabilitiesRead(.success(.object(["driver": .bool(true)])))
        #expect(!availability.offersMembersUpdate)
    }

    @Test("A new edit has nothing to save; picking and clearing changes the roster Save sends")
    func editTogglesAndSends() throws {
        var edit = MembersEdit(room: Self.room, bots: try Self.bots(), seatable: ["writer", "ops", "scout", "research"])
        #expect(edit.picked == ["writer", "ops"])
        #expect(!edit.canSave(busy: false, saving: false))
        #expect(edit.footer == "2 of 6 · A group chat needs at least 2 Bots. Pick another before you clear one.")
        // At two, clearing does nothing.
        edit.toggle(try Self.row(edit, "ops"))
        #expect(edit.picked == ["writer", "ops"])
        edit.toggle(try Self.row(edit, "scout"))
        edit.toggle(try Self.row(edit, "ops"))
        #expect(edit.picked == ["writer", "scout"])
        #expect(edit.canSave(busy: false, saving: false))
        #expect(!edit.canSave(busy: true, saving: false))
        #expect(edit.footer == "2 of 6 · A group chat needs at least 2 Bots. Pick another before you clear one.")
        edit.toggle(try Self.row(edit, "research"))
        #expect(edit.footer == "3 of 6 · Added Bots read the recent history on their first turn. Removed Bots take no more turns.")
        let params = edit.params(room: Self.room, eventID: "ev-1")
        #expect(params["expected_revision"] == .number(4))
        #expect(params["members"]?.arrayValue?.compactMap { $0["member_id"]?.stringValue } == ["writer", "scout", "research"])
    }

    @Test("A Bot Hermes can't seat, a seat on another computer and a seventh Bot can't be picked")
    func rowsThatCantChange() throws {
        let room = GroupRoom(id: "r", name: "R", members: [Self.member("writer"), Self.member("ops", peer: true)], revision: 1)
        var edit = MembersEdit(room: room, bots: try Self.bots() + [Self.bot("legal", title: "Legal")],
                               seatable: ["writer", "research", "design", "qa", "sales", "legal"])
        let kept = try Self.row(edit, "ops")
        #expect(kept.isKept)
        #expect(!edit.canToggle(kept))
        #expect(edit.caption(kept) == "@ops · On another computer, keeps its seat")
        let scout = try Self.row(edit, "scout")
        #expect(scout.isUnavailable)
        #expect(edit.caption(scout) == "@scout · Can't join group chats yet")
        for id in ["research", "design", "qa", "sales"] { edit.toggle(try Self.row(edit, id)) }
        #expect(edit.count == 6)
        #expect(edit.footer == "6 of 6 · A group chat has 2 to 6 Bots.")
        let legal = try Self.row(edit, "legal")
        #expect(!edit.canToggle(legal))
        #expect(edit.caption(legal) == "@legal · Clear a Bot to add this one")
        edit.toggle(legal)
        #expect(!edit.isOn(legal))
    }

    @Test("A room changed meanwhile keeps the person's own picks on top of its new members")
    func rebaseKeepsIntent() throws {
        var edit = MembersEdit(room: Self.room, bots: try Self.bots(), seatable: ["writer", "ops", "scout", "research"])
        edit.toggle(try Self.row(edit, "scout"))
        edit.toggle(try Self.row(edit, "ops"))
        let changed = GroupRoom(id: Self.room.id, name: "Launch", members: [Self.member("writer"), Self.member("ops"), Self.member("research")], revision: 5)
        let next = edit.rebased(on: changed, bots: try Self.bots(), seatable: ["writer", "ops", "scout", "research"])
        #expect(next.picked == ["writer", "research", "scout"])
        #expect(next.canSave(busy: false, saving: false))
        #expect(next.params(room: changed, eventID: "e")["expected_revision"] == .number(5))
    }

    @Test("A swap still lands when the room filled up meanwhile: the removal clears a seat first")
    func rebaseSwapInFullRoom() throws {
        let seatable: Set<String> = ["writer", "ops", "scout", "research", "design", "qa", "sales"]
        let five = GroupRoom(id: "r", name: "R", members: ["writer", "ops", "scout", "research", "design"].map { Self.member($0) }, revision: 1)
        var edit = MembersEdit(room: five, bots: try Self.bots(), seatable: seatable)
        edit.toggle(try Self.row(edit, "design"))
        edit.toggle(try Self.row(edit, "qa"))
        let six = GroupRoom(id: "r", name: "R", members: ["writer", "ops", "scout", "research", "design", "sales"].map { Self.member($0) }, revision: 2)
        let next = edit.rebased(on: six, bots: try Self.bots(), seatable: seatable)
        #expect(next.picked == ["writer", "ops", "scout", "research", "sales", "qa"])
    }

    @Test("Only Hermes's two plain refusals are quoted; the rest are said in the app's words")
    func membersRefusals() {
        let authority = MembersRefusal(GatewayRPCError(code: 4129, message: "Another gateway owns this room.", data: .object(["reason": .string("authority_conflict")])))
        #expect(authority.isHermesWords)
        #expect(authority.message == "Another gateway owns this room.")
        let conflict = MembersRefusal(GatewayRPCError(code: 4129, message: "room_membership_conflict", data: .object(["reason": .string("room_membership_conflict")])))
        #expect(!conflict.isHermesWords)
        #expect(conflict.reloadsMembers)
        #expect(conflict.message == "Someone changed the members while you were editing. Check them and save again.")
        let ineligible = MembersRefusal(GatewayRPCError(code: 5127, message: "A new Bot must be eligible on this gateway."))
        #expect(ineligible.isHermesWords)
        #expect(ineligible.rereadsSeatable)
        let other = MembersRefusal(GatewayRPCError(code: 5127, message: "handler error: boom"))
        #expect(!other.isHermesWords)
        #expect(!other.message.contains("boom"))
        #expect(other == .other)
    }

    @Test("A turn that stopped partway offers Retry and Discard; a refused Discard leaves Retry")
    func stoppedTurnTray() throws {
        let names = ["writer": "Ada"]
        let retry = RoomAttempt(taskID: "t1", memberID: "writer")
        let both = try #require(RoomTurnTray(retry: retry, discard: retry, memberName: { names[$0] }, canDiscard: true))
        #expect(both.title == "Ada's turn stopped partway")
        #expect(both.detail == "It may have acted already. Retry runs it again. Discard drops it.")
        let refused = try #require(RoomTurnTray(retry: retry, discard: retry, memberName: { names[$0] }, canDiscard: false))
        #expect(refused.discard == nil)
        #expect(refused.detail == "It may have acted already. Retry runs it again.")
        let unfinished = try #require(RoomTurnTray(retry: retry, discard: nil, memberName: { names[$0] }, canDiscard: true))
        #expect(unfinished.title == "Ada's turn didn't finish")
        #expect(unfinished.detail == nil)
        let prepare = try #require(RoomTurnTray(retry: RoomAttempt(taskID: "prepare:r1"), discard: nil, memberName: { names[$0] }, canDiscard: true))
        #expect(prepare.title == "A Bot's turn didn't finish.")
        let lost = try #require(RoomTurnTray(retry: nil, discard: retry, memberName: { names[$0] }, canDiscard: true))
        #expect(lost.title == "Ada's turn stopped partway")
        #expect(lost.retry == nil)
        #expect(lost.detail == "It may have acted already. Discard drops it.")
        #expect(RoomTurnTray(retry: nil, discard: retry, memberName: { names[$0] }, canDiscard: false) == nil)
        #expect(RoomTurnTray.confirmTitle(memberName: "Ada") == "Discard Ada's turn?")
        #expect(RoomTurnTray.refusal(GatewayRPCError(code: 4127, message: "This gateway doesn't own the room.")) == "This gateway doesn't own the room.")
    }
}
