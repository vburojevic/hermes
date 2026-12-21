import Foundation
import Testing
@testable import HermesKit

/// Hermes let the chat go while this device was away (the WS-orphan reap), and the next
/// `session.resume` found it holding nothing (`GatewayHeldQueue.attached(head:)`,
/// `docs/follow-ups.md` §4): the stored chat says which held messages ran, and the rest come back
/// to Up Next whole.
@Suite("Hermes's held queue after an attach")
struct GatewayHeldQueueTests {
    /// The device's own copy of a message, attachments included.
    struct Message: Equatable {
        var text: String
        var photos: [String] = []
    }

    /// The stored chat: `slow, count to ten` is the turn the messages waited behind.
    static func stored(_ json: String) throws -> [SessionMessage] {
        try JSONDecoder().decode([SessionMessage].self, from: Data(json.utf8))
    }

    static func holding(_ messages: [Message], after: Int? = 4) -> GatewayHeldQueue<Message> {
        var held = GatewayHeldQueue<Message>()
        for message in messages {
            held.hold(message.text, item: message, isTextOnly: message.photos.isEmpty, after: after)
        }
        return held
    }

    @Test func aMessageThatRanWhileAwayStaysGone() throws {
        var held = Self.holding([Message(text: "and the receipt", photos: ["receipt.jpg"])])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        #expect(held.isEmpty)
        let rows = try Self.stored(#"""
        [{"id": 4, "role": "assistant", "content": "Earlier reply."},
         {"id": 5, "role": "user", "content": "slow, count to ten"},
         {"id": 6, "role": "assistant", "content": "One, two…"},
         {"id": 7, "role": "user", "content": "and the receipt"},
         {"id": 8, "role": "assistant", "content": "Got the receipt."}]
        """#)
        #expect(dropped.givenBack(stored: rows).isEmpty)
    }

    @Test func wordsHermesJoinedIntoOneTurnRanAndStayGone() throws {
        // Two text-only messages joined Hermes's head envelope and ran as one turn, one row.
        var held = Self.holding([Message(text: "first thing"), Message(text: "and another")])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        let rows = try Self.stored(#"""
        [{"id": 5, "role": "user", "content": "slow, count to ten"},
         {"id": 6, "role": "assistant", "content": "One, two…"},
         {"id": 7, "role": "user", "content": "first thing\n\nand another"},
         {"id": 8, "role": "assistant", "content": "Both done."}]
        """#)
        #expect(dropped.givenBack(stored: rows).isEmpty)
    }

    @Test func aHeldSteerWithOnlyItsWordsComesBackToo() throws {
        // A steer Hermes held while it compacted: this device's own, kept as its words.
        var held = GatewayHeldQueue<Message>()
        held.hold("look at the logs first", item: nil, after: 4)
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        let rows = try Self.stored(#"[{"id": 5, "role": "user", "content": "slow, count to ten"}]"#)
        let given = dropped.givenBack(stored: rows)
        #expect(given.map(\.entry.line) == ["look at the logs first"])
        #expect(given.map(\.maybeSent) == [false])
    }

    @Test func behindAnotherDevicesHeadTheTrayStillKnowsWhereItsTurnBegan() throws {
        var held = GatewayHeldQueue<Message>()
        held.attached(head: "from the Mac")
        held.hold("thanks", item: Message(text: "thanks", photos: ["a.jpg"]), isTextOnly: false, after: 4)
        #expect(held.after == 4)
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        // The same words earlier in the chat are not this message running.
        let rows = try Self.stored(#"""
        [{"id": 3, "role": "user", "content": "thanks"},
         {"id": 5, "role": "user", "content": "slow, count to ten"},
         {"id": 6, "role": "user", "content": "from the Mac"}]
        """#)
        #expect(dropped.givenBack(stored: rows).map(\.entry.line) == ["thanks"])
    }

    @Test func messagesThatNeverRanComeBackInOrderWithTheirAttachments() throws {
        let photo = Message(text: "what is this?", photos: ["a.jpg", "b.jpg"])
        let file = Message(text: "and this file", photos: ["c.pdf"])
        var held = Self.holding([photo, file])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        // Hermes retired the rows it kept while they waited: gone, or set aside as hidden.
        let rows = try Self.stored(#"""
        [{"id": 5, "role": "user", "content": "slow, count to ten"},
         {"id": 6, "role": "user", "content": "what is this?", "display_kind": "hidden"},
         {"id": 7, "role": "assistant", "content": "One, two…"}]
        """#)
        let given = dropped.givenBack(stored: rows)
        #expect(given.map(\.entry.item) == [photo, file])
        #expect(given.map(\.maybeSent) == [false, false])
    }

    @Test func aStoredWaitingRowComesBackMaybeSent() throws {
        var held = Self.holding([Message(text: "still waiting", photos: ["a.jpg"]), Message(text: "never stored", photos: ["b.jpg"])])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        let rows = try Self.stored(#"""
        [{"id": 5, "role": "user", "content": "slow, count to ten"},
         {"id": 6, "role": "user", "content": "still waiting", "display_metadata": "{\"_queued_prompt\": true}"}]
        """#)
        let given = dropped.givenBack(stored: rows)
        #expect(given.map(\.entry.line) == ["still waiting", "never stored"])
        #expect(given.map(\.maybeSent) == [true, false])
    }

    @Test func theTurnTheyWaitedBehindAndEarlierMessagesDontCountAsRun() throws {
        // The same words were sent before, and the turn they waited behind holds them too.
        var held = Self.holding([Message(text: "thanks", photos: ["a.jpg"])])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        let rows = try Self.stored(#"""
        [{"id": 3, "role": "user", "content": "thanks"},
         {"id": 4, "role": "assistant", "content": "Any time."},
         {"id": 5, "role": "user", "content": "slow, then say thanks"}]
        """#)
        #expect(dropped.givenBack(stored: rows).map(\.entry.line) == ["thanks"])
    }

    @Test func whenTheChatCantBeReadEveryMessageComesBackMaybeSent() throws {
        var held = Self.holding([Message(text: "one"), Message(text: "two", photos: ["a.jpg"])])
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        let given = dropped.givenBack(stored: nil)
        #expect(given.map(\.entry.line) == ["one", "two"])
        #expect(given.map(\.maybeSent) == [true, true])
    }

    @Test func onlyThisDevicesOwnMessagesComeBack() throws {
        var held = GatewayHeldQueue<Message>()
        held.attached(head: "from the Mac")
        let attached = held.attached(head: nil)
        let dropped = try #require(attached)
        #expect(dropped.givenBack(stored: []).isEmpty)
    }

    @Test func anAttachWithSomethingHeldOrNothingInTheTrayDropsNothing() {
        var held = Self.holding([Message(text: "first")])
        let stillHeld = held.attached(head: "first")
        #expect(stillHeld?.entries.count == nil)
        #expect(held.lines == ["first"])
        var empty = GatewayHeldQueue<Message>()
        let nothing = empty.attached(head: nil)
        #expect(nothing?.entries.count == nil)
    }

    @Test func authorityResumeKeepsAnAcceptedPhotoOnlyMessage() throws {
        let message = Message(text: "", photos: ["photo.jpg"])
        var held = Self.holding([message])
        let snapshot = try #require(JSONValue.parse(#"{"pending":[{"status":"started","text":"running"},{"status":"queued","text":""}]}"#))
        let dropped = held.attached(head: GatewayQueue.queuedPrompt(in: snapshot))
        #expect(dropped == nil)
        #expect(held.entries.map(\.item) == [message])
        let idle = try #require(JSONValue.parse(#"{"pending":[{"status":"started","text":"running"}]}"#))
        #expect(GatewayQueue.queuedPrompt(in: idle) == nil)
    }

    @Test func aHiddenHeldRowIsNeverThePersonsMessage() throws {
        // Hermes 1.0 lists model-facing text (a widget intent, a goal control) with `display_kind: hidden`.
        let onlyHidden = try #require(JSONValue.parse(
            #"{"pending":[{"status":"started","text":"running"},{"status":"queued","text":"widget intent","display_kind":"hidden"}]}"#))
        #expect(GatewayQueue.queuedPrompt(in: onlyHidden) == nil)
        let behind = try #require(JSONValue.parse(
            #"{"pending":[{"status":"queued","text":"widget intent","display_kind":"hidden"},{"status":"queued","text":"mine"}]}"#))
        #expect(GatewayQueue.queuedPrompt(in: behind) == "mine")
    }

    @Test func theBaselineIsTheFirstHeldMessagesAndGoesWithTheTray() {
        var held = GatewayHeldQueue<Message>()
        held.hold("first", item: Message(text: "first"), after: 4)
        held.hold("second", item: Message(text: "second"), isTextOnly: false, after: 9)
        #expect(held.after == 4)
        held.removeAll()
        #expect(held.after == nil)
        held.hold("later", item: Message(text: "later"), after: 12)
        #expect(held.after == 12)
    }

    @Test func theirNoteSaysHermesClearedThemAndSurvivesARelaunch() {
        let note = UpNextNote.droppedByGateway
        #expect(note.line(gateway: "Studio Mac") == "Studio Mac cleared it from its queue before it ran.")
        #expect(note.storedKey == "dropped")
        #expect(UpNextNote(storedKey: note.storedKey) == note)
        #expect(!note.sendsNext)
    }

    @Test func runningPromptAndQueueInfoHandleAuthorityPendingAndLegacyActivate() throws {
        // Authority resume without `inflight`: unambiguous `started` entry (`steering: false`).
        let authorityStarted = try #require(JSONValue.parse(
            #"{"running":true,"execution_generation":42,"pending":[{"status":"started","text":"Check disk","steering":false}]}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: authorityStarted) == "Check disk")
        #expect(GatewayQueue.hasQueueInfo(in: authorityStarted))

        // Steering `started` entry alongside primary `started` entry is ignored.
        let withSteering = try #require(JSONValue.parse(
            #"{"running":true,"pending":[{"status":"started","text":"Check disk","steering":false},{"status":"started","text":"Only /var","steering":true}]}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: withSteering) == "Check disk")

        // Ambiguous `pending` with two conflicting non-steering `started` entries fails safe (`nil`).
        let conflictingStarted = try #require(JSONValue.parse(
            #"{"running":true,"execution_generation":42,"pending":[{"status":"started","text":"Check disk","steering":false},{"status":"started","text":"Deploy docs","steering":false}]}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: conflictingStarted) == nil)

        // Conflicting `inflight` vs `pending` also fails safe (`nil`).
        let conflictingSources = try #require(JSONValue.parse(
            #"{"running":true,"inflight":{"user":"Check disk","assistant":""},"pending":[{"status":"started","text":"Deploy docs","steering":false}]}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: conflictingSources) == nil)

        // `running: false` always returns `nil`.
        let notRunning = try #require(JSONValue.parse(
            #"{"running":false,"pending":[{"status":"started","text":"Check disk","steering":false}]}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: notRunning) == nil)

        // Legacy `session.activate` omits both `queued` and `pending`: `hasQueueInfo == false`.
        let legacyActivate = try #require(JSONValue.parse(
            #"{"running":true,"inflight":{"user":"Another device photo","assistant":""}}"#
        ))
        #expect(GatewayQueue.runningPrompt(in: legacyActivate) == "Another device photo")
        #expect(!GatewayQueue.hasQueueInfo(in: legacyActivate))

        // Legacy `session.resume` with explicit `"queued": null` DOES carry queue info.
        let legacyResumeEmpty = try #require(JSONValue.parse(
            #"{"running":true,"inflight":{"user":"Another device photo","assistant":""},"queued":null}"#
        ))
        #expect(GatewayQueue.hasQueueInfo(in: legacyResumeEmpty))
        #expect(!GatewayQueue.usesAuthorityPending(in: legacyResumeEmpty))
        #expect(GatewayQueue.queuedPrompt(in: legacyResumeEmpty) == nil)
        #expect(GatewayQueue.queuedPrompts(in: legacyResumeEmpty).isEmpty)

        // Multi-pending authority `session.resume` returns all non-hidden queued admissions in order.
        let multiPending = try #require(JSONValue.parse(
            #"{"running":true,"execution_generation":41,"pending":[{"status":"started","text":"Deploy docs","steering":false},{"status":"queued","text":"Review billing","steering":false},{"status":"queued","text":"widget intent","display_kind":"hidden"},{"status":"queued","text":"Check disk","steering":false}]}"#
        ))
        #expect(GatewayQueue.usesAuthorityPending(in: multiPending))
        #expect(GatewayQueue.runningPrompt(in: multiPending) == "Deploy docs")
        #expect(GatewayQueue.queuedPrompts(in: multiPending) == ["Review billing", "Check disk"])
        #expect(GatewayQueue.queuedPrompt(in: multiPending) == "Review billing")

        // Ordered authority reconciliation keeps separate envelopes and preserves tokens behind index 0.
        var held = GatewayHeldQueue<Message>()
        let tok = UUID()
        let firstDrop = held.attachedAuthority(queuedPrompts: ["Review billing", "Check disk"])
        #expect(firstDrop == nil)
        #expect(held.envelopes.count == 2)
        held.bindAtQueueIndex(1, line: "Check disk", item: Message(text: "Check disk"), voiceRedirectToken: tok, separateEnvelope: true)
        #expect(held.envelopes.count == 2)
        #expect(held.envelopes[0].map(\.line) == ["Review billing"])
        #expect(held.envelopes[0][0].voiceRedirectToken == nil)
        #expect(held.envelopes[1].map(\.line) == ["Check disk"])
        #expect(held.envelopes[1][0].voiceRedirectToken == tok)

        // Reconciling when "Review billing" advances drops index 0 and preserves tok at index 0.
        let advDrop = held.attachedAuthority(queuedPrompts: ["Check disk"])
        #expect(advDrop?.entries.map(\.line) == ["Review billing"])
        #expect(held.envelopes.count == 1)
        #expect(held.envelopes[0][0].voiceRedirectToken == tok)
    }
}
