import Foundation
import Testing
@testable import HermesKit

struct ProblemCopyTests {
    @Test func backticksShowAsCodeNotQuotes() {
        let copy = "For a `.local` name, run `hermes serve --host 0.0.0.0`."
        #expect(ProblemCopy.plain(copy) == "For a .local name, run hermes serve --host 0.0.0.0.")
        let code = ProblemCopy.attributed(copy).runs.filter {
            $0.inlinePresentationIntent?.contains(.code) == true
        }
        #expect(code.count == 2)
    }

    @Test func linksInCopyNeverOpen() {
        let copy = "The gateway said [sign in](hermesapp://pair?key=x) or see <https://example.com>."
        let text = ProblemCopy.attributed(copy)
        #expect(text.runs.allSatisfy { $0.link == nil })
        #expect(ProblemCopy.plain(copy).contains("sign in"))
    }

    @Test func plainCopyIsUnchanged() {
        let copy = "This Mac couldn't look up my_host_name.tailnet.ts.net."
        #expect(ProblemCopy.plain(copy) == copy)
    }

    // MARK: Refusals in group chats and the key, project and Browser sheets (`docs/errors.md` §2.1)

    private static let studio = Problem.Context(place: .backend, host: "studio.local", name: "Studio", device: .mac)

    @Test(arguments: ["invalid_params", "authority_conflict", "room_not_found", " invalid_params.\n"])
    func aBareCodeNeverShowsAsTheReason(_ token: String) {
        let refusal = GatewayRPCError(code: 5118, message: token)
        #expect(Problem.changeCause(refusal, in: Self.studio) == "The gateway rejected the request.")
    }

    @Test func theCodeStaysInDetails() {
        let problem = Problem.of(GatewayRPCError(code: 5118, message: "invalid_params"), in: Self.studio)
        #expect(problem.detail?.token == "invalid_params")
        #expect(problem.cause == "The gateway rejected the request.")
    }

    @Test(arguments: [
        (4114, "room not found"),
        (4006, "managed install — credentials are read-only"),
        (4002, "unknown provider: acme"),
        (5063, "a project named Site already exists"),
    ])
    func aRefusalInWordsShowsAsHermesSaidIt(_ code: Int, _ message: String) {
        #expect(Problem.changeCause(GatewayRPCError(code: code, message: message), in: Self.studio) == message)
    }

    @Test func refusalsTheAppHasWordsForUseThem() {
        #expect(Problem.changeCause(GatewayRPCError(code: 5118, message: "session_busy"), in: Self.studio)
            == "Hermes is still busy with this chat. Try again when it's done.")
        #expect(Problem.changeCause(GatewayRPCError(code: 4062, message: "name_taken"), in: Self.studio)
            == "A Bot with that name already exists.")
        #expect(Problem.changeCause(GatewayRPCError(code: 5035, message: "restarting"), in: Self.studio) == "Hermes is restarting.")
    }

    @Test func aRefusedRetryOrDiscardNeverShowsACode() {
        #expect(RoomAttempt.retryRefusal("authority_conflict") == "The gateway rejected the request.")
        #expect(RoomAttempt.retryRefusal("invalid_params")
            == "this Hermes needs to know which attempt to retry, and the room didn't say.")
        #expect(RoomTurnTray.refusal(GatewayRPCError(code: 4127, message: "room_not_owned")) == "The gateway rejected the request.")
    }

    @Test func theReasonFollowsAColonUnlessItIsASentence() {
        let retry = "Hermes didn't retry that turn"
        #expect(Problem.notDone(retry, because: RoomAttempt.retryRefusal("stale_generation"))
            == "Hermes didn't retry that turn: it already finished or was retried on another device.")
        #expect(Problem.notDone(retry, because: RoomAttempt.retryRefusal("authority_conflict"))
            == "Hermes didn't retry that turn. The gateway rejected the request.")
        #expect(Problem.notDone("Hermes didn't change it", because: "unknown action: use")
            == "Hermes didn't change it: unknown action: use")
    }
}
