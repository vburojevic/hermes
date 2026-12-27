import Foundation
import Testing
@testable import HermesKit

@Suite("Backend gateway frames")
struct GatewayFrameTests {
    @Test func classifiesEventsRequestsAndResponses() {
        let event = GatewayFrame.parse(#"{"jsonrpc":"2.0","method":"event","params":{"type":"message.delta","session_id":"ab12cd34","seq":7,"payload":{"text":"Hi"}}}"#)
        #expect(event == .event(GatewayEvent(type: "message.delta", sessionID: "ab12cd34", seq: 7, payload: .object(["text": .string("Hi")]))))

        guard case .request(let request)? = GatewayFrame.parse(#"{"jsonrpc":"2.0","id":"srq-1a2b","method":"approval","params":{"session_id":"ab12cd34","command":"rm -rf build"}}"#) else {
            Issue.record("expected a server request")
            return
        }
        #expect(request.id == "srq-1a2b")
        #expect(request.method == "approval")
        #expect(request.sessionID == "ab12cd34")

        guard case .response(let id, let result, let error)? = GatewayFrame.parse(#"{"jsonrpc":"2.0","id":"r3","result":{"ok":true}}"#) else {
            Issue.record("expected a response")
            return
        }
        #expect(id == "r3")
        #expect(result?["ok"]?.boolValue == true)
        #expect(error == nil)
    }

    @Test func numericIDsAndErrors() {
        guard case .response(let id, _, let error)? = GatewayFrame.parse(#"{"jsonrpc":"2.0","id":12,"error":{"code":4064,"message":"unknown profile"}}"#) else {
            Issue.record("expected an error response")
            return
        }
        #expect(id == "12")
        #expect(error?.code == 4064)
        #expect(error?.errorDescription == "That bot doesn't exist on this Hermes backend.")
        #expect(GatewayRPCError(code: 4001, message: "session not found").isSessionNotFound)
        // The session authority (Hermes Agent 0.23.3 and newer) answers 4001 for every refusal and
        // says which in `data.reason`: only `not_found` is a stale session.
        let refusal = { (reason: String) in
            GatewayRPCError(code: 4001, message: reason, data: .object(["reason": .string(reason)]))
        }
        #expect(refusal("not_found").isSessionNotFound)
        #expect(!refusal("invalid_params").isSessionNotFound)
        #expect(!refusal("permission_denied").isSessionNotFound)
        #expect(!refusal("runtime_draining").isSessionNotFound)
        #expect(!GatewayRPCError(code: 4001, message: "invalid_params").isSessionNotFound)
    }

    @Test func ignoresNonObjects() {
        #expect(GatewayFrame.parse("[1,2]") == nil)
        #expect(GatewayFrame.parse("not json") == nil)
        #expect(GatewayFrame.parse(#"{"jsonrpc":"2.0"}"#) == nil)
    }
}

@Suite("Backend sign-in")
struct BackendClientTests {
    @Test func readsTheInjectedSessionToken() {
        let html = #"<html><head><script>window.__HERMES_SESSION_TOKEN__="tok-\"abc\"-123";window.__HERMES_DASHBOARD_EMBEDDED_CHAT__=true;</script></head></html>"#
        #expect(BackendClient.sessionToken(inHTML: html) == #"tok-"abc"-123"#)
        #expect(BackendClient.sessionToken(inHTML: #"window.__HERMES_SESSION_TOKEN__ = "plain";"#) == "plain")
        #expect(BackendClient.sessionToken(inHTML: #"window.__HERMES_SESSION_TOKEN__="";"#) == nil)
        #expect(BackendClient.sessionToken(inHTML: "<html>login</html>") == nil)
    }

    /// A gateway's Webapp answers 404 or 503 with this page when it can't serve its own; a
    /// proxy's 503 has no reason, so it stays a busy answer.
    @Test func readsTheReasonOnHermesUnavailablePage() {
        let page = "<!doctype html><html lang=\"en\"><head><title>Hermes is unavailable</title></head><body>"
            + "<h1>Hermes is unavailable</h1><p>The Webapp is not built for this version of Hermes: hermes "
            + "update couldn&#x27;t rebuild it &amp; more.</p><p>Ask whoever runs this Hermes host to run "
            + "that command, then reload this page.</p></body></html>"
        #expect(BackendClient.unavailableReason(inPage: page)
            == "The Webapp is not built for this version of Hermes: hermes update couldn't rebuild it & more.")
        #expect(BackendClient.unavailableReason(inPage: "<html><body><h1>503 Service Unavailable</h1></body></html>") == nil)
        #expect(BackendClient.unavailableReason(inPage: "<h1>Hermes is unavailable</h1><p></p>") == nil)
    }

    @Test func statusDecoding() throws {
        let status = BackendStatus(json: try #require(JSONValue.parse(#"{"version":"0.21.6","auth_required":true,"auth_providers":["basic",{"name":"oidc"}],"install_id":"i-1"}"#)))
        #expect(status.version == "0.21.6")
        #expect(status.authRequired)
        #expect(status.authProviders == ["basic", "oidc"])
        #expect(status.supportsPassword)
    }

    @Test func aMissingRouteIsToldFromAMissingSession() {
        // Hermes' catch-all for an unmatched /api/* path, and a headless `hermes serve`: the route is gone.
        #expect(BackendClient.isUnroutedPath("No such API endpoint: /api/sessions/20261014_160946_5e552b/mutation-snapshot"))
        #expect(BackendClient.isUnroutedPath("Headless backend (hermes serve): web UI disabled"))
        // A handler's own 404 names the session or profile, and a bare Not Found proves nothing.
        #expect(!BackendClient.isUnroutedPath("Session not found"))
        #expect(!BackendClient.isUnroutedPath("not_found"))
        #expect(!BackendClient.isUnroutedPath("Not Found"))
    }
}

@Suite("Bot roster")
struct BotProfileTests {
    private func profile(_ json: String) throws -> BotProfile {
        BotProfile(json: try #require(JSONValue.parse(json)))
    }

    @Test func decodesARosterRow() throws {
        let now = Date().timeIntervalSince1970
        let bot = try profile("""
        {"name":"researcher","is_default":false,"model":"hermes-4","provider":"nous",
         "description":"Research Buddy — digs through papers","display_name":"",
         "previous_names":["scholar"],
         "last_session":{"id":"s1","title":"Notes","preview":"**Done** with the `summary`","last_active":\(now - 30)},
         "canonical_session":{"id":"c1","resolved_id":"c2","title":"Bot Chat","last_active":\(now - 600)},
         "ui_meta":{"hermes-bots":{"title":"Research Buddy","shape":"hexagon","color":"#22c55e","custom":true,"chat":"stale","created":1760000000000}},
         "ui_meta_revisions":{"hermes-bots":4},"has_avatar":false}
        """)
        #expect(bot.title == "Research Buddy")
        #expect(bot.handle == "researcher")
        #expect(bot.mentionTag == "research-buddy")
        #expect(bot.role == "digs through papers")
        #expect(bot.canonicalSession?.resolvedID == "c2")
        #expect(bot.meta.raw["chat"] == nil)
        #expect(bot.meta.shape == "hexagon")
        #expect(bot.metaRevision == 4)
        #expect(bot.activitySession?.id == "s1")
        #expect(bot.isActive())
        // The row previews its Bot Chat, which is empty here, not the newer "Notes" session.
        #expect(bot.preview == nil)
        #expect(bot.meta.created == Date(timeIntervalSince1970: 1_760_000_000))
    }

    @Test func primaryProfileIsHermes() throws {
        let bot = try profile(#"{"name":"default","is_default":true,"display_name":""}"#)
        #expect(bot.title == "Hermes")
        #expect(bot.handle == "hermes")
        #expect(bot.mentionTag == "hermes")
        #expect(bot.canonicalSession == nil)
        #expect(!bot.isActive())
    }

    @Test func titleFallsBackToTheProfileName() throws {
        #expect(try profile(#"{"name":"code_reviewer"}"#).title == "Code Reviewer")
        #expect(try profile(#"{"name":"ops","display_name":"Ops Desk"}"#).title == "Ops Desk")
    }

    @Test func agentMessagesPreviewWithTheSender() throws {
        let bot = try profile(#"{"name":"writer","last_session":{"id":"s","preview":"Message from 🤖 Research Buddy (@researcher): Here are the papers."}}"#)
        #expect(bot.preview == "Research Buddy: Here are the papers.")
    }

    @Test func agentMessagesReadAsMessagingABot() throws {
        #expect(ToolDescriptor.describe("message_agent").doneTitle == "Messaged a Bot")
        let arguments = JSONValue.parse(#"{"target":"researcher","message":"Could you dig into speculative decoding?"}"#)
        #expect(ToolDescriptor.argumentPreview(name: "message_agent", arguments: arguments) == "Could you dig into speculative decoding?")
    }

    @Test func previewsFlattenMarkdownLists() throws {
        #expect(BotMentions.stripMarkdown("Your **digest** is in:\n\n- **One**: first\n- Two\n1. Three") == "Your digest is in: One: first Two Three")
        #expect(BotMentions.stripMarkdown("Your **digest** is in:   - **One**: first") == "Your digest is in: One: first")
        #expect(BotMentions.stripMarkdown("## Heading\n> quoted [link](https://x.dev)") == "Heading quoted link")
        #expect(BotMentions.stripMarkdown("Mac mini - home server") == "Mac mini - home server")
    }

    @Test func workerHeartbeatCountsAsActive() throws {
        let beat = Date().timeIntervalSince1970 - 120
        let bot = try profile(#"{"name":"w","worker_session":{"id":"w1","last_active":\#(beat)}}"#)
        #expect(bot.isActive())
        #expect(!bot.isActive(now: Date().addingTimeInterval(60)))
    }

    /// The roster kept on the device (the app's `RosterCache`) is the rows as they came: a launch
    /// that starts from it shows the same Bots, Bot Chats and look.
    @Test func aKeptRowComesBackAsTheSameBot() throws {
        let row = try #require(JSONValue.parse(#"""
        {"name":"engineer","is_default":false,"display_name":"Engineer","description":"Lead — builds things",
         "model":"gpt-6-sol","provider":"openai-codex","previous_names":["dev"],"has_avatar":true,
         "ui_meta":{"hermes-bots":{"title":"Engineer","shape":"hex","color":"hsl(210 68% 58%)","imageKind":"photo","pinned":true}},
         "ui_meta_revisions":{"hermes-bots":4},
         "last_session":{"id":"s1","resolved_id":"r1","title":"Deploy","preview":"Done, it's live.","last_active":1792240000.5},
         "canonical_session":{"id":"c1","resolved_id":"c1r","title":"Engineer","preview":"Hi","last_active":1792239000}}
        """#))
        let kept = try JSONDecoder().decode([JSONValue].self, from: JSONEncoder().encode([row]))
        #expect(kept == [row])
        #expect(BotProfile(json: try #require(kept.first)) == BotProfile(json: row))
    }
}

@Suite("Bot mentions")
struct BotMentionTests {
    private let roster: [BotProfile] = [
        BotProfile(json: JSONValue.parse(#"{"name":"default","is_default":true}"#)!),
        BotProfile(json: JSONValue.parse(#"{"name":"researcher","previous_names":["scholar"],"ui_meta":{"hermes-bots":{"title":"Research Buddy"}}}"#)!),
        BotProfile(json: JSONValue.parse(#"{"name":"writer","display_name":"Ada"}"#)!),
        BotProfile(json: JSONValue.parse(#"{"name":"editor","display_name":"Ada"}"#)!),
    ]

    @Test func slugs() {
        #expect(BotMentions.slug("Research Buddy") == "research-buddy")
        #expect(BotMentions.slug("  Café  Crème! ") == "cafe-creme")
    }

    @Test func resolvesHandlesFriendlyNamesAndOldNames() {
        let resolved = BotMentions.resolve("Ask @research-buddy, @hermes and @scholar", roster: roster, excluding: nil)
        #expect(resolved.map(\.bot.name) == ["researcher", "default"])
        #expect(resolved.map(\.token) == ["research-buddy", "hermes"])
    }

    @Test func ambiguousFormsAndTheActiveBotAreIgnored() {
        #expect(BotMentions.resolve("@ada please", roster: roster, excluding: nil).isEmpty)
        #expect(BotMentions.resolve("@writer and @researcher", roster: roster, excluding: "writer").map(\.bot.name) == ["researcher"])
    }

    @Test func codeIsNotAMention() {
        #expect(BotMentions.resolve("run `@researcher` now\n```\n@writer\n```", roster: roster, excluding: nil).isEmpty)
        #expect(BotMentions.resolve("mail me@writer.com", roster: roster, excluding: nil).isEmpty)
    }

    @Test func promptNoteRoundTrips() {
        let text = "Can @researchbuddy help?"
        let prompt = BotMentions.prompt(for: text, roster: roster, activeBot: "default")
        #expect(prompt.hasPrefix(text))
        #expect(prompt.contains(#"@researchbuddy = agent profile "researcher" ("Research Buddy") (message_agent target: "researcher")"#))
        #expect(prompt.hasSuffix("say so.]"))
        #expect(BotMentions.stripNote(prompt) == text)
        #expect(BotMentions.prompt(for: "no mentions", roster: roster, activeBot: nil) == "no mentions")
    }

    @Test func agentMessageForms() {
        let modern = BotMentions.parseAgentMessage("Message from 🤖 Research Buddy (@researcher): Found 3 papers.\nMore.")
        #expect(modern == BotMentions.AgentMessage(senderName: "Research Buddy", senderHandle: "researcher", body: "Found 3 papers.\nMore."))
        let legacy = BotMentions.parseAgentMessage("Message from agent 'writer': draft ready")
        #expect(legacy?.senderHandle == "writer")
        #expect(legacy?.body == "draft ready")
        #expect(BotMentions.parseAgentMessage("Hello there") == nil)
    }
}

@Suite("Bot routines")
struct BotRoutineTests {
    @Test func aRoutineShowsBeforeTheGatewayAnswers() throws {
        let made = BotRoutine(making: "Digest", for: "researcher", prompt: "Summarise", schedule: "0 8 * * *", deliver: "bot-chat", id: "new-1")
        #expect(made.deliversToBotChat && !made.isPaused && made.taggedBot == "researcher")
        let json = try #require(JSONValue.parse(#"{"job_id":"r1","name":"[bot:researcher] Digest","enabled":true,"state":"scheduled"}"#))
        let routine = try #require(BotRoutine(json: json))
        #expect(routine.paused(true).isPaused)
        #expect(!routine.paused(true).paused(false).isPaused)
    }

    @Test func parsesTaggedJobs() throws {
        let json = try #require(JSONValue.parse("""
        {"job_id":"j1","name":"[bot:researcher] Morning digest","prompt_preview":"Summarise arXiv","schedule":"0 8 * * *",
         "deliver":"bot-chat","enabled":true,"state":"scheduled","next_run_at":"2026-10-13T08:00:00+00:00","last_status":"ok"}
        """))
        let routine = try #require(BotRoutine(json: json))
        #expect(routine.id == "j1")
        #expect(routine.taggedBot == "researcher")
        #expect(routine.title == "Morning digest")
        #expect(routine.deliversToBotChat)
        #expect(!routine.isPaused)
        #expect(!routine.hasFailed)
        #expect(routine.nextRunAt == ISO8601DateFormatter().date(from: "2026-10-13T08:00:00Z"))
    }

    @Test func untaggedAndFailingJobs() throws {
        let json = try #require(JSONValue.parse(#"{"id":"j2","name":"","enabled":false,"last_status":"error","last_error":"boom"}"#))
        let routine = try #require(BotRoutine(json: json))
        #expect(routine.taggedBot == nil)
        #expect(routine.title == "Untitled routine")
        #expect(routine.isPaused)
        #expect(routine.hasFailed)
        #expect(routine.issue == "boom")
        #expect(routine.deliver == "local")
    }
}

@Suite("Backend turn events")
struct GatewayTurnDecoderTests {
    private func decode(_ type: String, _ payload: String, seq: Int? = 1) -> [TurnEvent] {
        GatewayTurnDecoder.decode(GatewayEvent(type: type, sessionID: "s", seq: seq, payload: JSONValue.parse(payload)!)).map(\.event)
    }

    @Test func streamingAndTools() {
        #expect(decode("message.delta", #"{"text":"Hel"}"#) == [.textDelta("Hel")])
        #expect(decode("message.interim", #"{"text":"Checking","already_streamed":true}"#) == [.commentary("Checking", alreadyStreamed: true)])
        #expect(decode("reasoning.delta", #"{"text":"think"}"#) == [.reasoning("think", replacing: false)])
        #expect(decode("reasoning.available", #"{"text":"all of it"}"#) == [.reasoning("all of it", replacing: true)])
        #expect(decode("tool.start", #"{"tool_id":"call_1","name":"terminal","context":"ls -la","args":{"command":"ls -la"}}"#)
            == [.toolStarted(id: "call_1", name: "terminal", preview: "ls -la", at: nil),
                .toolArguments(id: "call_1", name: "terminal", arguments: .object(["command": .string("ls -la")]))])
        #expect(decode("tool.complete", #"{"tool_id":"call_1","name":"terminal","duration_s":1.5,"summary":"2 files","result":{"output":"a b"}}"#)
            == [.toolFinished(id: "call_1", name: "terminal", failed: false, duration: 1.5, resultPreview: "2 files", at: nil)])
        #expect(decode("tool.start", #"{"tool_id":"x","name":"_internal"}"#).isEmpty)
    }

    @Test func completionStates() {
        guard case .completed(let output, let usage, _)? = decode("message.complete", #"{"text":"Done.","status":"complete","usage":{"input_tokens":3,"output_tokens":2,"total_tokens":5}}"#).last else {
            Issue.record("expected completion")
            return
        }
        #expect(output == "Done.")
        #expect(usage?.totalTokens == 5)
        #expect(decode("message.complete", #"{"text":"partial","status":"interrupted"}"#) == [.finalText("partial"), .cancelled])
        #expect(decode("message.complete", #"{"text":"","status":"error","error":"quota"}"#) == [.finalText(""), .failed("quota")])
    }

    // MARK: Failure reasons (docs/errors.md §8.2)

    /// The reason a failed `message.complete` ends with.
    private func reason(_ payload: String) -> String?? {
        guard case .failed(let message)? = decode("message.complete", payload).last else { return .none }
        return .some(message)
    }

    /// A provider's safety block, as #250 saw it: the words in the reply's place, `failure_reason`
    /// "unknown", and a surface that says another try fails the same way.
    private let safetyBlock = #"""
    {"status": "error", "failure_reason": "unknown",
     "text": "Your request was blocked by the provider's safety system.",
     "error_surface": {"layer": "provider", "code": "unknown", "retryable": false, "provider": "anthropic", "provider_label": "Anthropic"}}
    """#

    @Test func aSafetyBlockSaysTheProvidersWordsNeverUnknown() {
        let events = decode("message.complete", safetyBlock)
        #expect(events == [
            .finalText("Your request was blocked by the provider's safety system."),
            .providerFailure(ProviderFailure(layer: "provider", code: nil, retryable: false, provider: "anthropic", providerLabel: "Anthropic")),
            .failed("Your request was blocked by the provider's safety system."),
        ])
        var live = LiveTurn(id: "t", sessionID: "s")
        for event in events { live.apply(SequencedTurnEvent(seq: nil, event: event)) }
        #expect(live.turn.providerFailure?.retryHelps == false)
        #expect(live.turn.providerProblem == nil)
    }

    @Test func hermesErrorStillComesFirst() {
        let payload = #"{"status": "error", "error": "Error code: 400 - prompt blocked", "failure_reason": "unknown", "text": "The model provider returned an error. Your message was not answered."}"#
        #expect(reason(payload) == "Error code: 400 - prompt blocked")
        // An `error` that is itself the placeholder falls through to the text.
        #expect(reason(#"{"status": "error", "error": "unknown", "text": "Blocked."}"#) == "Blocked.")
    }

    @Test func aSurfaceWithoutTextSaysItsTitleAndProvider() {
        #expect(reason(#"{"status": "error", "text": "", "failure_reason": "unknown", "error_surface": {"layer": "provider", "code": "content_policy_blocked", "retryable": false, "provider": "anthropic", "provider_label": "Anthropic"}}"#)
            == "The model provider refused this request (content policy) (Anthropic)")
        // An unclassified code says its layer; no label says the slug.
        #expect(reason(#"{"status": "error", "error_surface": {"layer": "streaming", "code": "unknown", "provider": "openrouter"}}"#)
            == "The connection to the model provider dropped mid-reply (openrouter)")
        // Neither code nor layer known: Hermes's default, never "unknown".
        #expect(reason(#"{"status": "error", "error_surface": {"layer": "unknown", "code": "unknown"}}"#) == "The request failed")
        // The surface's own words beat the title.
        #expect(reason(#"{"status": "error", "error_surface": {"layer": "billing", "code": "billing", "message": "Usage limit reached until 14:00."}}"#)
            == "Usage limit reached until 14:00.")
    }

    @Test func retainedAnswerTextIsNeverTheReason() {
        // `partial`: the text is what the reply had got to, not error copy.
        let payload = #"{"status": "error", "partial": true, "text": "Here are the first three steps", "error_surface": {"layer": "streaming", "code": "timeout"}}"#
        #expect(reason(payload) == "The model provider did not answer in time")
        #expect(decode("message.complete", payload).first == .finalText("Here are the first three steps"))
    }

    @Test func aBareFailureReasonIsSaidInWordsOrNotAtAll() {
        #expect(reason(#"{"status": "error", "text": "", "failure_reason": "unknown"}"#) == .some(nil))
        #expect(reason(#"{"status": "error", "text": "", "failure_reason": "billing"}"#) == "The model provider reports no credit left")
        #expect(reason(#"{"status": "error", "text": "", "failure_reason": "something_new"}"#) == .some(nil))
    }

    @Test func authFailuresKeepTheirProblem() {
        let oauth = decode("message.complete", #"{"status": "error", "text": "", "failure_reason": "unknown", "error_surface": {"layer": "auth", "code": "auth", "retryable": false, "provider": "openai-codex", "provider_label": "OpenAI Codex", "auth_kind": "oauth"}}"#)
        #expect(oauth == [
            .finalText(""),
            .providerFailure(ProviderFailure(layer: "auth", code: "auth", retryable: false, provider: "openai-codex", providerLabel: "OpenAI Codex")),
            .providerProblem(ProviderProblem(kind: .signIn, provider: "openai-codex", providerLabel: "OpenAI Codex")),
            .failed("The model provider rejected the API key (OpenAI Codex)"),
        ])
    }

    @Test func aFailureThatWontChangeOffersNoTryAgain() {
        #expect(Problem.runFailed("Blocked.", canRetry: true, retryHelps: false).actions.isEmpty)
        #expect(Problem.runFailed("Blocked.", canRetry: true).actions == [.tryAgain])
        // A run that may still be going offers Reload either way.
        #expect(Problem.runFailed("Blocked.", canRetry: false, retryHelps: false).actions == [.reload])
        #expect(ProviderFailure(retryable: nil).retryHelps)
    }

    @Test func sessionSignals() {
        #expect(decode("session.info", #"{"running":false}"#) == [.settled])
        #expect(decode("session.info", #"{"running":true}"#).isEmpty)
        #expect(decode("session.title", #"{"title":"Trip plan"}"#) == [.titleChanged("Trip plan")])
        #expect(decode("request.cancel", #"{"id":"srq-1","method":"approval","reason":"interrupted"}"#) == [.approvalResolved(requestID: nil)])
        #expect(decode("request.cancel", #"{"id":"srq-2","method":"clarify"}"#).isEmpty)
        #expect(decode("status.update", #"{"kind":"compacting","text":"Compacting context…"}"#) == [.status("Compacting context…"), .compacting(true)])
        #expect(decode("status.update", #"{"kind":"heartbeat","text":"♥"}"#).isEmpty)
        // A background process told Hermes it ended: for Hermes, not a status line (the step and
        // the chip show it). Other process statuses still show.
        #expect(decode("status.update", #"{"kind":"process","text":"Background Process Finished: make release"}"#).isEmpty)
        #expect(decode("status.update", #"{"kind":"process","text":"[IMPORTANT: Background process proc_3fa9c2d1e0b4 exited with code 1]"}"#).isEmpty)
        #expect(decode("status.update", #"{"kind":"process","text":"Resuming interrupted turn…"}"#) == [.status("Resuming interrupted turn…")])
        // Lasting diagnostics are notes on the turn, not the live status line.
        #expect(decode("status.update", #"{"kind":"lifecycle","text":"⚠ Compression model gpt-6-sol context is 272,000 tokens.\n  To make this permanent, edit config.yaml"}"#)
            == [.warning("Compression model gpt-6-sol context is 272,000 tokens.\n  To make this permanent, edit config.yaml")])
        #expect(decode("status.update", #"{"kind":"lifecycle","text":"⚠️ Tool guardrail halted terminal: loop"}"#) == [.warning("Tool guardrail halted terminal: loop")])
        #expect(decode("status.update", #"{"kind":"warn","text":"Memory provider unavailable"}"#) == [.warning("Memory provider unavailable")])
        // The gateway re-tags lifecycle text that mentions compression as `compacting`.
        #expect(decode("status.update", #"{"kind":"compacting","text":"⚠ Configured auxiliary compression provider 'openai-codex' is unavailable, so older messages in long chats will be cut without a summary."}"#)
            == [.warning("Configured auxiliary compression provider 'openai-codex' is unavailable, so older messages in long chats will be cut without a summary.")])
        #expect(decode("status.update", #"{"kind":"compacting","text":"Compacting context…"}"#) == [.status("Compacting context…"), .compacting(true)])
        #expect(decode("status.update", #"{"kind":"lifecycle","text":"⚠ Rate limited — waiting 5s"}"#) == [.status("⚠ Rate limited — waiting 5s")])
        #expect(decode("status.update", #"{"kind":"lifecycle","text":"↻ Stream interrupted — using delivered content as final response"}"#)
            == [.status("↻ Stream interrupted — using delivered content as final response")])
        #expect(decode("thinking.delta", #"{"text":"(◕‿◕) pondering"}"#).isEmpty)
        #expect(decode("thinking.delta", #"{"text":"⏳ Still waiting on the provider (40s)"}"#) == [.status("⏳ Still waiting on the provider (40s)")])
        #expect(GatewayTurnDecoder.decode(GatewayEvent(type: "message.delta", sessionID: "s", seq: 9, payload: .object(["text": .string("x")]))).first?.seq == 9)
    }

    @Test func approvalRequestsCarryTheirRPCID() throws {
        let request = GatewayServerRequest(id: "srq-9", method: "approval", params: try #require(JSONValue.parse(
            #"{"session_id":"s","request_id":"ap-1","command":"rm -rf build","description":"Delete build","choices":["once","session","deny"]}"#
        )))
        let approval = try #require(GatewayTurnDecoder.approval(from: request))
        #expect(approval.gatewayRequestID == "srq-9")
        #expect(approval.requestID == "ap-1")
        #expect(approval.choices == [.once, .session, .deny])
        #expect(GatewayTurnDecoder.approval(from: GatewayServerRequest(id: "srq-1", method: "clarify", params: .object([:]))) == nil)
    }
}

@Suite("Bot Chat transcripts")
struct BotChatTranscriptTests {
    @Test func agentMessagesAndMentionNotes() throws {
        let rows = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
        [{"id":1,"role":"user","content":"Message from 🤖 Research Buddy (@researcher): Found it.","timestamp":1760000000},
         {"id":2,"role":"user","content":"Ask @ada\n\n[@mentions resolved from the Bot Mode roster — the user is referring to: @ada = agent profile \"writer\". If …]","timestamp":1760000001}]
        """#.utf8))
        let items = TranscriptBuilder.build(rows)
        guard case .user(let dm) = items[0], case .user(let mine) = items[1] else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(dm.sender == AgentSender(name: "Research Buddy", handle: "researcher"))
        #expect(dm.text == "Found it.")
        #expect(mine.sender == nil)
        #expect(mine.text == "Ask @ada")
    }

    @Test func silenceMarkersFollowHermes() {
        for text in ["[SILENT]", " silent ", "NO_REPLY", "*NO_REPLY*", ".SILENT", "no reply", "[静默]"] {
            #expect(BotMentions.isSilenceMarker(text), "\(text)")
        }
        for text in ["", "[SILENT is mentioned here", "[SILENT] is mentioned here, but this is a real answer.", "Silent retry succeeded"] {
            #expect(!BotMentions.isSilenceMarker(text), "\(text)")
        }
    }

    @Test func silentRepliesVanishFromBotChats() throws {
        let rows = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
        [{"id":1,"role":"user","content":"What's new?","timestamp":1760000000},
         {"id":2,"role":"assistant","content":"Nothing yet.","timestamp":1760000001},
         {"id":3,"role":"user","content":"Your run finished.","display_kind":"internal_notification","timestamp":1760000002},
         {"id":4,"role":"assistant","content":"[SILENT]","timestamp":1760000003},
         {"id":5,"role":"user","content":"Still there?","timestamp":1760000004},
         {"id":6,"role":"assistant","content":"","tool_calls":[{"id":"c1","type":"function","function":{"name":"terminal","arguments":"{\"command\":\"ls\"}"}}],"timestamp":1760000005},
         {"id":7,"role":"tool","content":"ok","tool_call_id":"c1","tool_name":"terminal","timestamp":1760000006},
         {"id":8,"role":"assistant","content":"NO_REPLY","timestamp":1760000007}]
        """#.utf8))
        let bot = TranscriptBuilder.build(rows, hidesSilence: true)
        #expect(bot.count == 4)  // question, answer, "Still there?", and the turn that only ran a tool
        guard case .assistant(let toolTurn) = bot.last else {
            Issue.record("unexpected items \(bot)")
            return
        }
        #expect(toolTurn.answer.isEmpty)
        #expect(toolTurn.steps.count == 1)
        // Plain chats keep the marker, like Hermes.
        #expect(TranscriptBuilder.build(rows).count == 6)
    }

    /// A routine that ran a tool and then kept quiet leaves the reply before it alone: its steps
    /// are its own turn's, never the earlier reply's.
    @Test func aSilentTurnThatRanToolsKeepsTheReplyBeforeIt() throws {
        let rows = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
        [{"id":1,"role":"user","content":"When is the release?","timestamp":1760000000},
         {"id":2,"role":"assistant","content":"Friday at noon.","timestamp":1760000001},
         {"id":3,"role":"user","content":"[Cronjob \"Disk check\" output — scheduled job, not the user. Review it.]\n\nAll disks fine.","display_kind":"internal_notification","timestamp":1760000002},
         {"id":4,"role":"assistant","content":"","tool_calls":[{"id":"c1","type":"function","function":{"name":"terminal","arguments":"{\"command\":\"df -h\"}"}}],"timestamp":1760000003},
         {"id":5,"role":"tool","content":"ok","tool_call_id":"c1","tool_name":"terminal","timestamp":1760000004},
         {"id":6,"role":"assistant","content":"[SILENT]","timestamp":1760000005}]
        """#.utf8))
        let items = TranscriptBuilder.build(rows, hidesSilence: true)
        #expect(items.count == 3)
        guard items.count == 3, case .assistant(let reply) = items[1], case .assistant(let quiet) = items[2] else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(reply.answer == "Friday at noon.")
        #expect(reply.reading(stepsOpen: false)?.text == "Friday at noon.")
        #expect(reply.steps.isEmpty && !reply.keptQuiet)
        #expect(reply.finishedAt == Date(timeIntervalSince1970: 1_760_000_001))
        #expect(quiet.answer.isEmpty && quiet.keptQuiet)
        #expect(quiet.steps.count == 1)
        // The reply is still news; the silent turn never is.
        #expect(items.filter(UnreadCounter.counts).count == 1)
    }

    /// A compaction stores a delivery again without its `display_kind`. Its card must still go with a
    /// silent reply; a delivery the Bot answered and the person's own message stay.
    @Test func silentRepliesHideDeliveriesACompactionUntagged() throws {
        let rows = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
        [{"id":1,"role":"user","content":"[Cronjob \"Disk check\" output — scheduled job, not the user. Review it.]\n\nAll disks fine.","timestamp":1760000000},
         {"id":2,"role":"assistant","content":"[SILENT]","timestamp":1760000001},
         {"id":3,"role":"user","content":"Message from 🤖 Ada (@ada): the build is green.","timestamp":1760000002},
         {"id":4,"role":"assistant","content":"NO_REPLY","timestamp":1760000003},
         {"id":5,"role":"user","content":"[Cronjob \"Disk check\" output — scheduled job, not the user. Review it.]\n\nDisk 2 is 95% full.","timestamp":1760000004},
         {"id":6,"role":"assistant","content":"Disk 2 needs space.","timestamp":1760000005},
         {"id":7,"role":"user","content":"Thanks, leave it for now","timestamp":1760000006},
         {"id":8,"role":"assistant","content":"[SILENT]","timestamp":1760000007}]
        """#.utf8))
        let items = TranscriptBuilder.build(rows, hidesSilence: true)
        #expect(items.count == 3)
        guard case .user(let delivery) = items.first, case .user(let person) = items.last else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(delivery.text == "Disk 2 is 95% full.")
        #expect(person.isFromPerson && person.text == "Thanks, leave it for now")
        // Plain chats keep the marker and what it answered, like Hermes.
        #expect(TranscriptBuilder.build(rows).count == 8)
    }

    @Test func silentRepliesAreNotPreviews() throws {
        let bot = BotProfile(json: JSONValue.parse(#"{"name":"default","last_session":{"id":"s","preview":"[SILENT]"}}"#)!)
        #expect(bot.preview == nil)
        // The row previews its Bot Chat, even when a routine ran later (Desktop, #88200).
        let studio = BotProfile(json: JSONValue.parse(#"{"name":"studio","canonical_session":{"id":"c","preview":"Mostly. Both jobs work again.","last_active":100},"last_session":{"id":"cron","preview":"[IMPORTANT: The user has invoked the \"growth\" skill, indicat...","last_active":200}}"#)!)
        #expect(studio.preview == "Mostly. Both jobs work again.")
        #expect(studio.lastActive == Date(timeIntervalSince1970: 200))
        // Hermes' control frames read as what they are, or give way to the role line.
        func preview(_ text: String) -> String? {
            BotProfile(json: .object(["name": .string("x"), "description": .string("Helper"),
                                      "canonical_session": .object(["id": .string("c"), "preview": .string(text)])])).preview
        }
        #expect(preview("[IMPORTANT: The user has invoked the \"work\" skill, indicating...") == "Used the work skill")
        #expect(preview("[IMPORTANT: Background process proc_1 completed normally (exit...") == "A background process finished")
        #expect(preview("[IMPORTANT: Background process proc_1 exited (exit code 2).\nCommand: swift t...") == "A background process failed · exit 2")
        #expect(preview("[IMPORTANT: 3 background processes completed. Treat these resul...") == "3 background tasks finished")
        #expect(preview("[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once...") == "Steered the reply")
        #expect(preview("[IMPORTANT: Something internal happened...") == nil)
    }

    @Test func routineDeliveries() throws {
        let text = "[Cronjob \"[bot:researcher] Morning digest\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n**3** new papers"
        let delivery = try #require(BotMentions.parseRoutineDelivery(text))
        #expect(delivery.name == "Morning digest")
        #expect(delivery.output == "**3** new papers")
        let preview = try #require(BotMentions.parseRoutineDelivery("[Cronjob \"Backups\" output — scheduled job, not..."))
        #expect(preview.name == "Backups")
        #expect(preview.output.isEmpty)
        let bot = BotProfile(json: JSONValue.parse(#"{"name":"r","last_session":{"id":"s","preview":"[Cronjob \"[bot:r] Backups\" output — scheduled job, not..."}}"#)!)
        #expect(bot.preview == "⏰ Backups")
        #expect(BotMentions.parseRoutineDelivery("Hello") == nil)
    }

    /// Hermes tags a routine's delivery `internal_notification`; it still reads as the routine's
    /// message, and a turn that failed on it stays a notice with its whole sentence. Anything else
    /// delivered the same way is the automation's message, not a one-line notice.
    @Test func taggedRoutineDeliveriesAreMessages() throws {
        let rows = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
        [{"id":1,"role":"user","content":"[Cronjob \"cc-social-feed\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n**X** · 2 replies","display_kind":"internal_notification","timestamp":1760000000},
         {"id":2,"role":"assistant","content":"This turn did not complete. Some actions may already have run; verify their effects before resending.","display_kind":"failed_turn","timestamp":1760000001},
         {"id":3,"role":"user","content":"Your run finished.","display_kind":"internal_notification","timestamp":1760000002}]
        """#.utf8))
        let items = TranscriptBuilder.build(rows, hidesSilence: true)
        #expect(items.count == 3)
        guard case .user(let delivery) = items.first, case .notice(let failed) = items[1], case .user(let other) = items.last else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(delivery.routineName == "cc-social-feed")
        #expect(delivery.text == "**X** · 2 replies")
        #expect(failed.kind == "failed_turn")
        #expect(failed.text.hasSuffix("before resending."))
        #expect(other.delivery == .automation)
        #expect(other.text == "Your run finished.")
    }

    static let brief = """
    # 🤖 AI Dev Brief · Monday, 19 Oct

    **Signal:** Another quiet day. DeepSeek's new model now has independent scores, and a Claude Code plugin cuts down on approval prompts.

    1. **DeepSeek V4.1 Flash has independent scores** · `Models & APIs` Artificial Analysis ranks it #2 of 121 open-weight models, at $0.30/$1.20 per 1M tokens. → [Artificial Analysis](https://artificialanalysis.ai/models/deepseek)
    2. **Superlite runs Claude Code builds with one approval gate** · `Coding agents` You approve once, then it plans a task graph and runs independent tasks in parallel.
    """

    static func deliveryRows(reply: String, tools: Bool = false) throws -> [SessionMessage] {
        let delivery = "[Cronjob \"AI Dev Brief\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n" + brief
        var rows: [[String: Any]] = [["id": 1, "role": "user", "content": delivery, "display_kind": "internal_notification", "timestamp": 1760000000]]
        if tools {
            rows.append(["id": 2, "role": "assistant", "content": "", "timestamp": 1760000001,
                         "tool_calls": [["id": "c1", "type": "function", "function": ["name": "web_search", "arguments": "{}"]]]])
            rows.append(["id": 3, "role": "tool", "content": "{}", "tool_call_id": "c1", "tool_name": "web_search", "timestamp": 1760000002])
        }
        rows.append(["id": 4, "role": "assistant", "content": reply, "timestamp": 1760000003])
        return try JSONDecoder().decode([SessionMessage].self, from: JSONSerialization.data(withJSONObject: rows))
    }

    /// Hermes asks the Bot to summarize each delivery; a Bot that answers with the delivery again,
    /// in plain text, isn't shown twice (`TranscriptBuilder.withoutRoutineEchoes`).
    @Test func repliesThatRepeatARoutineDeliveryAreNotShown() throws {
        let echo = """
        AI DEV BRIEF · Monday, 19 Oct

        Signal: Another quiet day. DeepSeek's new model now has independent scores, and a Claude Code plugin cuts down on approval prompts.

        1. DeepSeek V4.1 Flash has independent scores Models & APIs Artificial Analysis ranks it #2 of 121 open-weight models, at $0.30/$1.20 per 1M tokens. -> https://artificialanalysis.ai/models/deepseek
        2. Superlite runs Claude Code builds with one approval gate Coding agents You approve once, then it plans a task graph and runs independent tasks in parallel.
        """
        let items = TranscriptBuilder.build(try Self.deliveryRows(reply: echo), hidesSilence: true)
        #expect(items.count == 1)
        guard case .user(let delivery) = items.first else {
            Issue.record("unexpected items \(items)")
            return
        }
        #expect(delivery.routineName == "AI Dev Brief")
        // A plain chat keeps every reply.
        #expect(TranscriptBuilder.build(try Self.deliveryRows(reply: echo)).count == 2)

        // The brief again with a note under it: the note is the reply.
        let note = "I'll check why the Reddit source came back empty before tomorrow's run."
        let noted = TranscriptBuilder.build(try Self.deliveryRows(reply: echo + "\n\n---\n\n" + note), hidesSilence: true)
        #expect(noted.count == 2)
        guard case .assistant(let reply) = noted.last else {
            Issue.record("unexpected items \(noted)")
            return
        }
        #expect(reply.answer == note)
    }

    /// The shape of a reply on 2026-10-20: a Bot repeated a routine's brief with its widget
    /// block as JSON (the plugin turns a widget fence it didn't write into json). Trimmed line by
    /// line it kept only "```json" and drew an empty code frame; a fence goes or stays whole.
    @Test func aRepeatedBriefWithItsWidgetAsJSONIsNotShown() throws {
        let payload = EchoedWidgetTests.reply.split(separator: "\n")[2]
        let headline = "Release day: three tools ship updates and two need a look."
        let delivery = "[Cronjob \"AI Dev Brief\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\n\(headline)\n\n```widget\n\(payload)\n```"
        let reply = "\(headline)\n\n```json\n\(payload)\n```"
        #expect(BotMentions.linesAdded(by: reply, to: delivery) == "")
        let rows: [[String: Any]] = [
            ["id": 1, "role": "user", "content": delivery, "display_kind": "internal_notification", "timestamp": 1760000000],
            ["id": 2, "role": "assistant", "content": reply, "timestamp": 1760000003],
        ]
        let items = TranscriptBuilder.build(try JSONDecoder().decode([SessionMessage].self, from: JSONSerialization.data(withJSONObject: rows)),
                                            hidesSilence: true)
        #expect(items.count == 1, "the routine's card already shows the brief")

        // A note and a block of its own stay, the block whole.
        let own = "\(reply)\n\nI fixed the feed config:\n\n```yaml\nsources:\n  - name: changelog\n    every: 1h\n```"
        let added = try #require(BotMentions.linesAdded(by: own, to: delivery))
        #expect(added == "I fixed the feed config:\n\n```yaml\nsources:\n  - name: changelog\n    every: 1h\n```")
    }

    @Test func repliesThatAddToARoutineDeliveryStay() throws {
        let summary = "Nothing needs you today. The one thing worth a look is DeepSeek's new Flash model: it scores second among open models, but it writes a lot, so budget for its output if you try it against your agent runs this week."
        #expect(TranscriptBuilder.build(try Self.deliveryRows(reply: summary), hidesSilence: true).count == 2)
        // Short replies stay whatever they repeat: a line and a question isn't a second brief.
        let short = "Another quiet day. DeepSeek's new model now has independent scores. Want the details?"
        #expect(TranscriptBuilder.build(try Self.deliveryRows(reply: short), hidesSilence: true).count == 2)
        // A Bot that acted on the delivery keeps its turn, steps and all, even when it quotes it.
        let quoted = Self.brief.replacingOccurrences(of: "**", with: "")
        let acted = TranscriptBuilder.build(try Self.deliveryRows(reply: quoted, tools: true), hidesSilence: true)
        #expect(acted.count == 2)
        #expect(BotMentions.repeats(quoted, of: Self.brief))
    }
}

@Suite("Live turns from the backend")
struct BackendLiveTurnTests {
    /// A Bot's face works while a tool runs and thinks otherwise (`docs/bot-faces.md` §5.1).
    @Test func knowsWhenAToolIsRunning() {
        var live = LiveTurn(id: "t", sessionID: "s")
        #expect(!live.isUsingTool)
        live.apply(SequencedTurnEvent(seq: 1, event: .toolStarted(id: "a", name: "terminal", preview: "ls", at: nil)))
        #expect(live.isUsingTool)
        live.apply(SequencedTurnEvent(seq: 2, event: .toolFinished(id: "a", name: "terminal", failed: false, duration: 1, resultPreview: "ok", at: nil)))
        #expect(!live.isUsingTool)
    }

    @Test func pairsParallelToolsByID() {
        var live = LiveTurn(id: "t", sessionID: "s")
        live.apply(SequencedTurnEvent(seq: 1, event: .toolStarted(id: "a", name: "web_search", preview: "one", at: nil)))
        live.apply(SequencedTurnEvent(seq: 2, event: .toolStarted(id: "b", name: "web_search", preview: "two", at: nil)))
        live.apply(SequencedTurnEvent(seq: 3, event: .toolFinished(id: "b", name: "web_search", failed: true, duration: 2, resultPreview: "err", at: nil)))
        let tools = live.turn.steps.compactMap { step -> ToolActivity? in
            if case .tool(let tool) = step { tool } else { nil }
        }
        #expect(tools.map(\.status) == [.running, .failed])
        #expect(tools[1].result == "err")
    }

    @Test func reasoningAppendsThenReplaces() {
        var live = LiveTurn(id: "t", sessionID: "s")
        live.apply(SequencedTurnEvent(seq: nil, event: .reasoning("Let me ", replacing: false)))
        live.apply(SequencedTurnEvent(seq: nil, event: .reasoning("think", replacing: false)))
        #expect(live.turn.reasoningText == "Let me think")
        live.apply(SequencedTurnEvent(seq: nil, event: .reasoning("Let me think it through.", replacing: true)))
        #expect(live.turn.reasoningText == "Let me think it through.")
        #expect(live.turn.steps.count == 1)
    }
}

@Suite("A running reply's outline")
struct TurnOutlineTests {
    /// The transcript lists the running reply by its outline, so it must hold still while the
    /// words stream in and change only when the row's place or its helpers do.
    @Test func holdsStillWhileWordsStream() {
        var live = LiveTurn(id: "t", sessionID: "s")
        live.apply(SequencedTurnEvent(seq: 1, event: .toolStarted(id: "a", name: "web_search", preview: "one", at: nil)))
        let before = live.turn.outline
        live.apply(SequencedTurnEvent(seq: 2, event: .toolFinished(id: "a", name: "web_search", failed: false, duration: 1, resultPreview: "ok", at: nil)))
        live.apply(SequencedTurnEvent(seq: 3, event: .textDelta("The answer ")))
        live.apply(SequencedTurnEvent(seq: 4, event: .textDelta("is 42.")))
        #expect(live.turn.outline == before)
        #expect(before.id == live.snapshot.id)
        #expect(before.isWorking)
        #expect(before.answer.isEmpty && before.steps.isEmpty)
    }

    @Test func keepsTheHelpersItStarted() {
        var live = LiveTurn(id: "t", sessionID: "s")
        live.apply(SequencedTurnEvent(seq: 1, event: .toolStarted(id: "d", name: "delegate_task", preview: "research", at: nil)))
        let outline = live.turn.outline
        #expect(outline.steps.count == 1)
        guard case .tool(let tool) = outline.steps.first else {
            Issue.record("expected the delegation")
            return
        }
        #expect(tool.name == "delegate_task")
    }
}

@Suite("Where the roster came from")
struct RosterLoadTests {
    @Test func theCachedListShowsBotsButIsntTheGatewaysAnswer() {
        var load = RosterLoad()
        #expect(!load.hasList)
        #expect(load.hasBot(listed: false) == nil)
        let shown = load.showCached()
        #expect(shown)
        #expect(load.hasList)
        #expect(!load.hasLiveList)
        // A Bot the copy doesn't name may have been made since.
        #expect(load.hasBot(listed: false) == nil)
        #expect(load.hasBot(listed: true) == true)
        load.gatewayAnswered()
        #expect(load.hasLiveList)
        #expect(load.hasBot(listed: false) == false)
    }

    @Test func theCacheNeverReplacesAListAlreadyShown() {
        var load = RosterLoad()
        load.gatewayAnswered()
        let shown = load.showCached()
        #expect(!shown)
        #expect(load.source == .gateway)
    }

    @Test func aNewAddressStartsOver() {
        var load = RosterLoad()
        load.gatewayAnswered()
        load.reset()
        #expect(!load.hasList)
        let shown = load.showCached()
        #expect(shown)
        #expect(load.source == .cache)
    }
}

@Suite("Bot Mode's wrong address and refused sign-in")
struct BotModeWarningTests {
    @Test func editGatewaySaysWhatTheAddressIs() throws {
        let gateway = try #require(BotModeWarning.check(.apiServer, address: "studio.local:8642"))
        #expect(gateway.title == "This is the gateway, not Bot Mode's backend")
        #expect(gateway.body.hasPrefix("studio.local:8642 answered as Hermes's API server."))
        #expect(gateway.steps?.contains("`hermes serve --host 0.0.0.0`") == true)
        #expect(gateway.source == "From studio.local:8642")
        // Edit Gateway has the fields themselves, so its card offers only Check Again.
        #expect(gateway.fix == nil)

        // Something other than Hermes has no card: the field's footer says so.
        #expect(BotModeWarning.check(.notHermes, address: "studio.local") == nil)

        let unsupported = try #require(BotModeWarning.check(.unsupported(providers: ["nous"]), address: "studio.local:9119"))
        #expect(unsupported.title == "Bot Mode can't sign in to this backend")
        #expect(unsupported.source == "From the backend at studio.local:9119")

        #expect(BotModeWarning.check(.backend(signIns: [.token], version: nil), address: "studio.local:9119") == nil)
        #expect(BotModeWarning.check(.unreachable("Timed out."), address: "studio.local:9119") == nil)
    }

    static let backend = Problem.Context(URL(string: "http://studio.local:9119")!, place: .backend, name: "Studio Mac", device: .iphone)

    private func facts(_ problem: Problem) -> GatewaySetupFacts {
        GatewaySetupFacts(gatewayName: "Studio Mac", gatewayOnline: true, botMode: .stopped(problem))
    }

    @Test func setupListsTheStoppedStateWithItsProblem() {
        let problem = Problem.botRefused(in: Self.backend)
        let refused = GatewaySetup.botMode(facts(problem))
        #expect(refused.state == .notSetUp)
        #expect(refused.detail?.hasPrefix(problem.headline) == true)
        #expect(refused.detail?.contains("Bot Mode stopped trying until you do.") == true)
        #expect(refused.fallback == problem.fallback)
        #expect(refused.fix?.title == "Edit Sign-In…")
        #expect(refused.fix?.action == .signIn)

        let wrong = GatewaySetup.botMode(facts(Problem.botWrongServer(address: "studio.local", in: Self.backend)))
        #expect(wrong.state == .notSetUp)
        #expect(wrong.detail?.hasPrefix("Bot Mode's address is the gateway, not its backend") == true)
        #expect(wrong.fix?.title == "Edit Backend…")
        #expect(wrong.fix?.action == .linkBotMode)

        // A cause the app retries by itself is Can't check, with no fix to open.
        let timedOut = Problem.of(HermesError.unreachable(host: "studio.local", reason: .timedOut), in: Self.backend)
        let away = GatewaySetup.botMode(facts(timedOut))
        #expect(away.state == .unknown)
        #expect(away.fix == nil)
    }

    @Test func featuresThatNeedBotModeSayItsShortCause() {
        let board = GatewaySetup.board(facts(Problem.botRefused(in: Self.backend)))
        #expect(board.state == .notSetUp)
        #expect(board.detail == "Needs Bot Mode: Sign-in needed")
        #expect(board.fix?.action == .signIn)

        let wrong = GatewaySetup.memory(facts(Problem.botWrongServer(address: "studio.local", in: Self.backend)))
        #expect(wrong.detail == "Needs Bot Mode: Wrong address")
        #expect(wrong.fix?.action == .linkBotMode)
    }

    @Test func setupFixFollowsTheProblemsPrimaryAction() {
        #expect(SetupFix(Problem.botSignInMissing(in: Self.backend))?.action == .signIn)
        #expect(SetupFix(Problem.botSignInMissing(in: Self.backend))?.title == "Sign In…")
        let timedOut = Problem.of(HermesError.unreachable(host: "studio.local", reason: .timedOut), in: Self.backend)
        #expect(SetupFix(timedOut) == nil)
    }
}

@Suite("Status words")
struct StatusWordsTests {
    static let gateway = Problem.Context(URL(string: "http://studio.local:8642")!, name: "Studio Mac", device: .iphone)

    @Test func aRetriedCauseCountsDown() {
        let refused = Problem.of(HermesError.unreachable(host: "studio.local", reason: .cannotConnect), in: Self.gateway)
        let words = StatusWords.gateway(refused, retrying: true, seconds: 8)
        #expect(words.tone == .retrying)
        #expect(words.line == "Can't reach · trying again in 8 s")
        #expect(words.title == "Can't reach")
        #expect(StatusWords.gateway(refused, retrying: true).line == "Can't reach · trying again")
        #expect(StatusWords.gateway(refused, retrying: false).line == "Can't reach")
    }

    @Test func aCauseOnlyThePersonFixesSaysNeedsYou() {
        let key = Problem.of(HermesError.unauthorized, in: Self.gateway)
        let words = StatusWords.gateway(key, retrying: true, seconds: 8)
        #expect(words.tone == .needsYou)
        #expect(words.line == "Needs you · Key rejected")
        #expect(words.detail == "Key rejected")
    }

    @Test func offlineSaysOffline() {
        let offline = Problem.of(HermesError.unreachable(host: "studio.local", reason: .offline), in: Self.gateway)
        #expect(StatusWords.gateway(offline, retrying: false).tone == .offline)
        #expect(StatusWords.gateway(offline, retrying: false).line == "Offline")
    }

    @Test func botModeKeepsChatsInView() {
        let backend = Problem.Context(URL(string: "http://studio.local:9119")!, place: .backend, name: "Studio Mac", device: .iphone)
        #expect(StatusWords.botMode(Problem.botSignInMissing(in: backend)).line == "Needs you · Sign-in needed")
        let timedOut = Problem.of(HermesError.unreachable(host: "studio.local", reason: .timedOut), in: backend)
        #expect(StatusWords.botMode(timedOut).line == "Bots offline · chats still work")
    }
}

@Suite("Bot Mode's backend check against a server")
struct BackendCheckServerTests {
    private static func json(_ status: Int, _ text: String) -> LoopbackServer.Answer {
        .page(status, "application/json", Data(text.utf8))
    }

    @Test func aBackendSaysWhichSignInsItTakes() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /api/status ")
                ? Self.json(200, #"{"version":"0.21.6","auth_required":true,"auth_providers":["session-token"]}"#)
                : Self.json(404, #"{"detail":"Not Found"}"#)
        }
        defer { server.stop() }
        let check = try await BackendClient(baseURL: server.baseURL, credential: nil).check()
        #expect(check == .backend(signIns: [.token], version: "0.21.6"))
        #expect(server.requests == ["GET /api/status HTTP/1.1"])
    }

    @Test func theGatewayAnswersAsHermessAPIServer() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /health ")
                ? Self.json(200, #"{"status":"ok","platform":"hermes-agent"}"#)
                : Self.json(404, #"{"error":{"message":"Not found"}}"#)
        }
        defer { server.stop() }
        #expect(try await BackendClient(baseURL: server.baseURL, credential: nil).check() == .apiServer)
    }

    @Test func somethingElseIsNotHermes() async throws {
        let server = try await LoopbackServer.start { _, _ in
            .page(200, "text/html", Data("<html>router</html>".utf8))
        }
        defer { server.stop() }
        #expect(try await BackendClient(baseURL: server.baseURL, credential: nil).check() == .notHermes)
    }

    @Test func aRefusedSignInIsNotSentAgainUntilSomethingChanges() async throws {
        let server = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /api/sessions") ? Self.json(401, #"{"detail":"Unauthorized"}"#) : Self.json(404, "{}")
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("wrong"))
        let asked = { server.requests.filter { $0.hasPrefix("GET /api/sessions") }.count }

        await #expect(throws: BackendClient.Failure.signInRequired) { try await client.recentSessions(profile: nil) }
        #expect(await client.isRefused)
        for _ in 0..<3 {
            await #expect(throws: BackendClient.Failure.signInRequired) { try await client.recentSessions(profile: nil) }
        }
        #expect(asked() == 1)

        // Check Again lets one more through.
        await client.allowRequests()
        _ = try? await client.recentSessions(profile: nil)
        #expect(asked() == 2)

        // So does a new sign-in.
        await client.useSessionToken("another")
        #expect(await !client.isRefused)
        _ = try? await client.recentSessions(profile: nil)
        #expect(asked() == 3)

        // A wrong address holds requests back the same way.
        await client.refuse()
        _ = try? await client.recentSessions(profile: nil)
        #expect(asked() == 3)
    }

    /// Edit Gateway's Save never waits on Bot Mode (`docs/setup.md` §4.1): with a refused
    /// sign-in or the gateway's address, the edits are saved as typed and Bot Mode starts
    /// stopped, so the backend hears nothing more until something changes.
    @Test func saveWithARefusedSignInOrTheGatewaysAddressKeepsTheEditsAndStaysStopped() async throws {
        // The gateway's own address, typed as Bot Mode's.
        let gateway = try await LoopbackServer.start { line, _ in
            line.hasPrefix("GET /health ")
                ? Self.json(200, #"{"status":"ok","platform":"hermes-agent"}"#)
                : Self.json(404, #"{"error":{"message":"Not found"}}"#)
        }
        defer { gateway.stop() }
        let onGateway = BackendLink(url: gateway.baseURL, signIn: .token)
        let check = try await BackendClient(baseURL: gateway.baseURL, credential: nil).check()
        let wrong = BotModeSave(link: onGateway, typedToken: " typed ", check: check, signInRefused: false)
        #expect(wrong.stop == .wrongServer)
        #expect(wrong.link == onGateway)
        #expect(wrong.credential == .sessionToken("typed"))
        let askedGateway = gateway.requests.count
        let held = BackendClient(baseURL: gateway.baseURL, credential: wrong.credential)
        await held.refuse()
        _ = try? await held.recentSessions(profile: nil)
        #expect(gateway.requests.count == askedGateway)

        // A backend that refuses the typed token.
        let backend = try await LoopbackServer.start { line, _ in
            if line.hasPrefix("GET /api/status ") {
                return Self.json(200, #"{"version":"0.21.6","auth_required":true,"auth_providers":["session-token"]}"#)
            }
            return Self.json(401, #"{"detail":"Unauthorized"}"#)
        }
        defer { backend.stop() }
        let typed = BackendLink(url: backend.baseURL, signIn: .token)
        let status = try await BackendClient(baseURL: backend.baseURL, credential: nil).check()
        // The token is offered, so Save tries it once.
        #expect(BotModeSave(link: typed, typedToken: "wrong", check: status, signInRefused: false).stop == nil)
        let refused = BotModeSave(link: typed, typedToken: "wrong", check: status, signInRefused: true)
        #expect(refused.stop == .refused)
        #expect(refused.link == typed)
        #expect(refused.credential == .sessionToken("wrong"))
        let client = BackendClient(baseURL: backend.baseURL, credential: refused.credential)
        await client.refuse()
        for _ in 0..<3 { _ = try? await client.recentSessions(profile: nil) }
        #expect(await client.isRefused)
        #expect(backend.requests.filter { !$0.hasPrefix("GET /api/status ") }.isEmpty)

        // A password on a backend that has none is refused before it's sent.
        let password = BackendLink(url: backend.baseURL, signIn: .password, username: "admin")
        let unoffered = BotModeSave(link: password, typedToken: "", check: status, signInRefused: false)
        #expect(unoffered.stop == .refused)
        #expect(unoffered.credential == nil)
        // An address that didn't answer may yet work: Bot Mode connects as usual.
        #expect(BotModeSave(link: typed, typedToken: "t", check: .unreachable("Timed out."), signInRefused: false).stop == nil)
    }
}
