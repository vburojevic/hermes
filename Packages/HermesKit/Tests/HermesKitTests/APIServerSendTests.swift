import Foundation
import Testing
@testable import HermesKit

/// Sending over the API server (`docs/chat.md` §4c): its bare refusals in words, and a run Hermes
/// queued behind another.
@Suite("Sending over the API server")
struct APIServerSendTests {
    @Test func storeRefusalsWithOnlyTheirReasonAreWords() {
        let refused = HermesError.server(status: 409, code: "permission_denied", message: "permission_denied")
        #expect(refused.errorDescription?.contains("permission_denied") == false)
        #expect(HermesError.server(status: 409, code: "queue_full", message: "queue_full").errorDescription?.contains("waiting") == true)
        // A message of its own stays Hermes's.
        #expect(HermesError.server(status: 409, code: "run_not_active", message: "Run is not active").errorDescription == "Run is not active")
    }

    /// Hermes answers a busy store, a retiring runtime and a chat that moved with a 503 that names
    /// only its reason: each reads in words, as a refusal, and asking again can help. The first two
    /// also refuse approvals, answers and Stop, so their words don't assume a message.
    @Test(arguments: [
        ("storage_unavailable", "Hermes couldn't save this chat just now. Try again in a moment."),
        ("runtime_draining", "Hermes isn't taking requests right now, usually because it's restarting. Try again in a moment."),
        ("chain_moved", "This chat changed while Hermes was taking your message. Send it again."),
    ])
    func retryableStoreRefusalsAreWords(code: String, words: String) {
        let refused = HermesError.server(status: 503, code: code, message: code)
        #expect(refused.errorDescription == words)
        #expect(refused.errorDescription?.contains("_") == false)
        #expect(refused.isRefusal)
        #expect(refused.isTransient)
        #expect(refused.refusalOffersRetry)
        // The API server's envelope (`_openai_error(reason, code=reason)`) decodes to just that.
        let body = Data(#"{"error": {"message": "\#(code)", "type": "invalid_request_error", "code": "\#(code)"}}"#.utf8)
        #expect(HermesError.from(status: 503, body: body, contentType: "application/json") == refused)
    }

    @Test func aRunHermesQueuedSaysSo() throws {
        let queued = try JSONDecoder().decode(RunStatus.self, from: Data(#"{"run_id": "r", "status": "queued"}"#.utf8))
        #expect(queued.isQueued)
        let running = try JSONDecoder().decode(RunStatus.self, from: Data(#"{"run_id": "r", "status": "running"}"#.utf8))
        #expect(!running.isQueued)
    }
}
