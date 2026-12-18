import Foundation
import Testing
@testable import HermesKit

/// A Bot Chat's Stop on Hermes's session authority names the running turn's execution, and Hermes
/// keeps its queue (`docs/chat.md` §4c, `docs/follow-ups.md` §4).
@Suite("Stop names the turn it stops")
struct BotStopTests {
    @Test("Stop, then the queued message: a late Stop still names the stopped turn, never the next")
    func stopThenQueuedSend() {
        var fence = ExecutionFence()
        var hold = NextTurnHold<Int?>()
        // The first message runs as execution 7; a second waits in Hermes's queue behind it.
        fence.event(7, turn: "first")
        #expect(fence.generation(for: "first") == 7)
        // Stop goes, the first turn ends, and Hermes starts the queued message as execution 8
        // right after its idle notice: its events wait while the app finishes the first turn.
        let start = hold.holds(8, startsTurn: true, turnEnded: true)
        #expect(start)
        // A Stop tapped again meanwhile still names the stopped turn, which Hermes refuses
        // (`stale_generation`) instead of stopping the queued message.
        #expect(fence.generation(for: "first") == 7)
        // The first turn settles; the held events reach the next turn, named by them.
        for generation in hold.release() { fence.event(generation, turn: "queued") }
        #expect(fence.generation(for: "first") == nil)
        #expect(fence.generation(for: "queued") == 8)
    }

    @Test("A resume names a turn only until its own events do")
    func resumeNeverOverridesTheTurnsEvents() {
        var fence = ExecutionFence()
        // Attached mid-turn: nothing has named it yet, so the resume does.
        fence.resumed(4, turn: "attached")
        #expect(fence.generation(for: "attached") == 4)
        // Its events say which execution it is.
        fence.event(5, turn: "attached")
        // A resume answered after Hermes moved on to the next message never renames this turn.
        fence.resumed(6, turn: "attached")
        #expect(fence.generation(for: "attached") == 5)
        // Events from the legacy dispatcher name nothing.
        fence.event(nil, turn: "attached")
        #expect(fence.generation(for: "attached") == 5)
    }

    @Test("Verified promotion advances the fence while ordinary resume still refuses to overwrite")
    func promotedTransitionsFenceWhileResumedStaysGuarded() throws {
        var fence = ExecutionFence()
        fence.event(41, turn: "live-predecessor")
        #expect(fence.generation(for: "live-predecessor") == 41)

        // Ordinary stale-resume protection: resumed() never overwrites the same turnID.
        fence.resumed(42, turn: "live-predecessor")
        #expect(fence.generation(for: "live-predecessor") == 41)

        // Verified successor promotion explicitly transitions the fence to the successor's generation.
        fence.promoted(42, turn: "live-predecessor")
        #expect(fence.generation(for: "live-predecessor") == 42)
        let params = try GatewaySocket.interruptParams(
            sessionID: "s1",
            profile: nil,
            generation: fence.generation(for: "live-predecessor"),
            authority: true
        )
        #expect(params["execution_generation"] == .number(42))
    }

    @Test("The legacy dispatcher takes the session alone")
    func legacyParams() throws {
        let params = try GatewaySocket.interruptParams(sessionID: "s1", profile: "researcher", generation: 3, authority: false)
        #expect(params == ["session_id": .string("s1")])
    }

    @Test("The session authority takes the generation and the profile")
    func authorityParams() throws {
        let params = try GatewaySocket.interruptParams(sessionID: "s1", profile: "researcher", generation: 3, authority: true)
        #expect(params == ["session_id": .string("s1"), "execution_generation": .number(3), "profile": .string("researcher")])
        let gatewayOwn = try GatewaySocket.interruptParams(sessionID: "s1", profile: nil, generation: 3, authority: true)
        #expect(gatewayOwn == ["session_id": .string("s1"), "execution_generation": .number(3)])
    }

    @Test("A Stop that can't name the execution never goes to the session authority")
    func authorityWithoutGeneration() {
        #expect(throws: GatewaySocket.Failure.missingExecutionGeneration) {
            try GatewaySocket.interruptParams(sessionID: "s1", profile: nil, generation: nil, authority: true)
        }
    }

    @Test("Taken: the legacy dispatcher empties its queue, the session authority keeps it")
    func taken() {
        #expect(BotStopOutcome(authority: false, error: nil) == .taken(queueCleared: true))
        #expect(BotStopOutcome(authority: true, error: nil) == .taken(queueCleared: false))
    }

    @Test("Lost on the way: the turn may still be running")
    func unanswered() {
        #expect(BotStopOutcome(authority: true, error: URLError(.timedOut)) == .unanswered)
        #expect(BotStopOutcome(authority: false, error: GatewaySocket.Failure.timedOut(method: "session.interrupt")) == .unanswered)
        #expect(BotStopOutcome(authority: false, error: GatewaySocket.Failure.notConnected) == .unanswered)
    }

    @Test("Not named yet: nothing went, and the turn goes on")
    func notNamed() {
        let outcome = BotStopOutcome(authority: true, error: GatewaySocket.Failure.missingExecutionGeneration)
        #expect(outcome == .refused(reason: nil, turnGoesOn: true))
    }
}
