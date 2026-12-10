import Foundation
import Testing
@testable import HermesKit

/// The calls Hermes Agent 1.0's session authority changed shape for, and what the app makes of
/// its answers: `session.mutate` (branch, rewind, move), steer and redirect, a joined turn's clock,
/// a group chat's Retry, a workspace move's result and Think's levels.
struct HermesV1WireTests {
    private actor Calls {
        var sent: [(String, [String: JSONValue])] = []
        func add(_ method: String, _ params: [String: JSONValue]) { sent.append((method, params)) }
        var mutates: [[String: JSONValue]] { sent.filter { $0.0 == "session.mutate" }.map(\.1) }
    }

    private func snapshot(revision: Int, generation: Int) -> JSONValue {
        .object(["session_id": .string("s1"), "revision": .number(Double(revision)),
                 "execution_generation": .number(Double(generation)), "subscription_id": .string("sub1")])
    }

    // MARK: session.mutate

    @Test("A change carries exactly the fences session.resume reported, plus the Bot's profile")
    func mutateParams() async throws {
        let calls = Calls()
        let mutation = SessionMutation(profile: "ops") { method, params in
            await calls.add(method, params)
            return method == "session.mutate" ? .object(["branched_session_id": .string("s2")]) : snapshot(revision: 4, generation: 2)
        }
        let result = try await mutation.apply(sessionID: "s1", operation: "branch",
                                              payload: ["through_message_id": .number(12)], requestID: "r1")
        #expect(result["branched_session_id"]?.stringValue == "s2")
        let sent = await calls.mutates
        #expect(sent.count == 1)
        let params = try #require(sent.first)
        #expect(Set(params.keys) == ["session_id", "request_id", "expected_revision", "expected_generation", "operation", "payload", "profile"])
        #expect(params["expected_revision"]?.truncatedIntValue == 4)
        #expect(params["expected_generation"]?.truncatedIntValue == 2)
        #expect(params["operation"]?.stringValue == "branch")
        #expect(params["profile"]?.stringValue == "ops")
    }

    @Test("A change that lost a race goes once more with the fresh fences and the same request id")
    func mutateRetriesOnce() async throws {
        let calls = Calls()
        let mutation = SessionMutation(profile: nil) { method, params in
            await calls.add(method, params)
            guard method == "session.mutate" else { return snapshot(revision: 1, generation: 1) }
            if await calls.mutates.count == 1 {
                throw GatewayRPCError(code: 4001, message: "revision_conflict", data: .object([
                    "reason": .string("revision_conflict"), "revision": .number(3), "execution_generation": .number(2)]))
            }
            return .object(["ok": .bool(true)])
        }
        _ = try await mutation.apply(sessionID: "s1", operation: "rewind", payload: ["target_message_id": .number(7)], requestID: "r1")
        let sent = await calls.mutates
        #expect(sent.count == 2)
        #expect(sent[1]["expected_revision"]?.truncatedIntValue == 3)
        #expect(sent[1]["expected_generation"]?.truncatedIntValue == 2)
        #expect(sent.map { $0["request_id"]?.stringValue } == ["r1", "r1"])
        #expect(sent[0]["profile"] == nil)
    }

    @Test("A second lost race, or a busy chat, is shown in words")
    func mutateRefusals() async throws {
        let conflict = GatewayRPCError(code: 4001, message: "stale_generation", data: .object([
            "reason": .string("stale_generation"), "revision": .number(3), "execution_generation": .number(2)]))
        let racing = SessionMutation(profile: nil) { method, _ in
            if method == "session.mutate" { throw conflict }
            return snapshot(revision: 1, generation: 1)
        }
        await #expect(throws: SessionMutation.Refusal.self) {
            try await racing.apply(sessionID: "s1", operation: "branch", payload: [:])
        }
        let busy = SessionMutation.refusal(GatewayRPCError(code: 4001, message: "session_busy", data: .object(["reason": .string("session_busy")])),
                                           operation: "workspace")
        #expect((busy as? LocalizedError)?.errorDescription == "Hermes is still writing a reply in this chat. Move it when the reply is done.")
        let raced = SessionMutation.refusal(conflict, operation: "rewind")
        #expect((raced as? LocalizedError)?.errorDescription == "This chat changed on another device. Try again.")
        // Not a refusal: a gateway without the method stays as it was.
        let missing = GatewayRPCError(code: -32601, message: "method not found")
        #expect(SessionMutation.refusal(missing, operation: "branch") as? GatewayRPCError == missing)
    }

    @Test("A snapshot without fences is no change at all")
    func mutateNeedsFences() async {
        let mutation = SessionMutation(profile: nil) { _, _ in .object(["session_id": .string("s1")]) }
        await #expect(throws: GatewayRPCError.self) {
            try await mutation.apply(sessionID: "s1", operation: "branch", payload: [:])
        }
    }

    @Test("Stored row ids and detach params")
    func mutateHelpers() {
        #expect(SessionMutation.storedMessageID(rowID: "m42") == 42)
        #expect(SessionMutation.storedMessageID(rowID: "live-1") == nil)
        #expect(SessionMutation.storedMessageID(rowID: "m0") == nil)
        let detach = SessionMutation.detachParams(sessionID: "s1", subscriptionID: "sub1", profile: nil)
        #expect(Set(detach.keys) == ["session_id", "subscription_id"])
        #expect(SessionMutation.Fences(snapshot: snapshot(revision: 2, generation: 5), sessionID: "x")
                == SessionMutation.Fences(sessionID: "s1", revision: 2, generation: 5, subscriptionID: "sub1"))
    }

    // MARK: Steer and redirect

    @Test("A correction names the turn's generation on the authority and nothing extra before it")
    func correction() throws {
        let legacy = try SessionWire.correction(sessionID: "s1", text: "shorter", profile: "ops", generation: 3, sessionAuthority: false)
        #expect(Set(legacy.keys) == ["session_id", "text"])
        let authority = try SessionWire.correction(sessionID: "s1", text: "shorter", profile: "ops", generation: 3, sessionAuthority: true)
        #expect(Set(authority.keys) == ["session_id", "text", "execution_generation", "profile"])
        #expect(authority["execution_generation"]?.truncatedIntValue == 3)
        #expect(throws: GatewaySocket.Failure.self) {
            try SessionWire.correction(sessionID: "s1", text: "shorter", profile: nil, generation: nil, sessionAuthority: true)
        }
        // A correction that never went falls to the next message, read as a turn still starting.
        #expect(SteerOutcome.failed(GatewaySocket.Failure.missingExecutionGeneration) == .nextMessage)
        #expect(SendsNextReason.steer(error: GatewaySocket.Failure.missingExecutionGeneration, turnRunning: true,
                                      waitingForApproval: false, attached: true) == .turnStarting)
    }

    // MARK: A joined turn's clock

    @Test("A joined turn's clock starts at the reported time, else the stored message it answers")
    func joinedStart() {
        let asked = Date(timeIntervalSince1970: 1_000)
        let reported = Date(timeIntervalSince1970: 2_000)
        let now = Date(timeIntervalSince1970: 1_060)
        let user: [TranscriptItem] = [.user(UserEntry(id: "m1", text: "Hi", timestamp: asked))]
        #expect(LiveTurn.joinedStart(reported: reported, items: user, now: now) == reported)
        #expect(LiveTurn.joinedStart(reported: nil, items: user, now: now) == asked)
        #expect(LiveTurn.joinedStart(reported: nil, items: user + [.assistant(AssistantTurn(id: "t1", answer: "Hello"))], now: now) == nil)
        #expect(LiveTurn.joinedStart(reported: nil, items: [], now: now) == nil)
    }

    @Test("A stored message from the future or long ago starts a joined turn's clock now")
    func joinedStartIgnoresAnUnlikelyMessageTime() {
        let asked = Date(timeIntervalSince1970: 100_000)
        let user: [TranscriptItem] = [.user(UserEntry(id: "m1", text: "Hi", timestamp: asked))]
        // The gateway's clock is ahead of this device's.
        #expect(LiveTurn.joinedStart(reported: nil, items: user, now: asked.addingTimeInterval(-30)) == nil)
        // Older than the window: the turn more likely answers a message not stored yet.
        #expect(LiveTurn.joinedStart(reported: nil, items: user, now: asked.addingTimeInterval(LiveTurn.joinedStartWindow + 1)) == nil)
        #expect(LiveTurn.joinedStart(reported: nil, items: user, now: asked.addingTimeInterval(LiveTurn.joinedStartWindow)) == asked)
        // Hermes's own reported time is kept as it is.
        let reported = asked.addingTimeInterval(-LiveTurn.joinedStartWindow * 2)
        #expect(LiveTurn.joinedStart(reported: reported, items: user, now: asked) == reported)
    }

    // MARK: Group chat Retry

    @Test("Retry names the exact attempt Hermes reported, and never makes one up")
    func roomAttempt() throws {
        let full = try #require(RoomAttempt(action: .object([
            "kind": .string("retry"), "task_id": .string("t1"), "member_id": .string("ops"), "execution_generation": .number(2)])))
        let params = full.params(roomID: "room1")
        #expect(Set(params.keys) == ["room_id", "task_id", "member_id", "execution_generation"])
        #expect(params["execution_generation"]?.truncatedIntValue == 2)
        let older = try #require(RoomAttempt(action: .object(["task_id": .string("t1"), "execution_generation": .number(0)])))
        #expect(Set(older.params(roomID: "room1").keys) == ["room_id", "task_id"])
        #expect(RoomAttempt(action: .object(["member_id": .string("ops")])) == nil)
    }

    @Test("Hermes 1.0's bare refusal reasons read as words; an older Hermes's sentence shows as it came")
    func retryRefusal() {
        #expect(RoomAttempt.retryRefusal("stale_generation") == "it already finished or was retried on another device.")
        #expect(RoomAttempt.retryRefusal("session_busy") == "it may still be running. Try again once it stops.")
        #expect(RoomAttempt.retryRefusal("The room is gone.") == "The room is gone.")
    }

    // MARK: Workspace move

    @Test("A move outside a repository has no branch or root")
    func workspaceMove() {
        let repo = WorkspaceMove(result: .object(["cwd": .string("/w/app"), "branch": .string("main"), "git_repo_root": .string("/w/app")]), asked: "/w/app/")
        #expect(repo == WorkspaceMove(cwd: "/w/app", branch: "main", gitRepoRoot: "/w/app"))
        let plain = WorkspaceMove(result: .object(["cwd": .string("/tmp/notes"), "branch": .null, "git_repo_root": .null]), asked: "/tmp/notes")
        #expect(plain == WorkspaceMove(cwd: "/tmp/notes", branch: "", gitRepoRoot: ""))
        #expect(WorkspaceMove(result: .object([:]), asked: "/a").cwd == "/a")
    }

    // MARK: Think's levels

    @Test("Think offers Off plus the model's declared levels, or the whole ladder without any")
    func offeredEfforts() {
        #expect(ReasoningEffort.offered(declared: nil) == ReasoningEffort.allCases)
        #expect(ReasoningEffort.offered(declared: ["HIGH", "low", "turbo"]) == [.off, .low, .high])
        #expect(ReasoningEffort.offered(declared: ["turbo"]) == ReasoningEffort.allCases)
    }

    @Test("An unoffered level clamps to the nearest weaker one, else the weakest, never Off")
    func clampedEfforts() {
        let declared = ["low", "high"]
        #expect(ReasoningEffort.high.clamped(to: declared) == .high)
        #expect(ReasoningEffort.max.clamped(to: declared) == .high)
        #expect(ReasoningEffort.medium.clamped(to: declared) == .low)
        #expect(ReasoningEffort.minimal.clamped(to: declared) == .low)
        #expect(ReasoningEffort.off.clamped(to: declared) == .off)
    }

    @Test("Declared levels come from the chosen model's provider row, the default model's without a pick")
    func declaredEfforts() throws {
        let json = """
        {"model": "gpt-6-sol", "provider": "openai-codex", "providers": [
          {"slug": "openai-codex", "name": "OpenAI Codex", "is_current": true, "models": ["gpt-6-sol"],
           "capabilities": {"gpt-6-sol": {"reasoning": true, "reasoning_efforts": ["low", "medium", "high"]}}},
          {"slug": "anthropic", "name": "Anthropic", "is_current": false, "models": ["claude-opus-5-5"],
           "capabilities": {"claude-opus-5-5": {"reasoning": true}}}
        ]}
        """
        let options = try JSONDecoder().decode(ModelOptions.self, from: Data(json.utf8))
        #expect(options.declaredEfforts(for: nil) == ["low", "medium", "high"])
        #expect(options.declaredEfforts(for: ModelSelection(provider: "anthropic", model: "claude-opus-5-5")) == nil)
        #expect(options.declaredEfforts(for: ModelSelection(provider: "openai-codex", model: "gpt-6-sol")) == ["low", "medium", "high"])
    }

    /// 1.0's `/api/status.session_relay` (web_server_session_relay.py `snapshot`): only `starting` says
    /// the gateway isn't up yet; `ready`, `unavailable`, `local` and older backends without it don't.
    @Test func statusSaysWhenTheGatewayIsStillStarting() throws {
        func status(_ text: String) throws -> BackendStatus { BackendStatus(json: try #require(JSONValue.parse(text))) }
        #expect(try status(#"{"version":"1.0.0","session_relay":{"mode":"gateway","state":"starting","reason":null}}"#).gatewayStarting)
        for state in ["ready", "unavailable", "local"] {
            #expect(try !status(#"{"version":"1.0.0","session_relay":{"mode":"gateway","state":"\#(state)"}}"#).gatewayStarting)
        }
        #expect(try !status(#"{"version":"0.23.4"}"#).gatewayStarting)
    }
}
