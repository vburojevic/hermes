import Foundation
import Testing
@testable import HermesKit

/// The calls Hermes Agent 1.0's session authority changed shape for, and what the app makes of
/// its answers: `session.mutate` (branch, rewind, move, compact), steer and redirect, a joined
/// turn's clock, a group chat's Retry, a workspace move's result and Think's levels.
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

    // MARK: Compact

    @Test("Compacting is one fenced session.mutate with an empty payload, retried once after a lost race")
    func compactParams() async throws {
        let calls = Calls()
        let mutation = SessionMutation(profile: "ops") { method, params in
            await calls.add(method, params)
            guard method == "session.mutate" else { return snapshot(revision: 6, generation: 3) }
            if await calls.mutates.count == 1 {
                throw GatewayRPCError(code: 4001, message: "stale_generation", data: .object([
                    "reason": .string("stale_generation"), "revision": .number(7), "execution_generation": .number(4)]))
            }
            return try #require(JSONValue.parse("""
                {"session_id": "s1", "revision": 8, "execution_generation": 5, "operation": "compress",
                 "target_session_id": "s1", "previous_target_session_id": "s1", "message_count": 4,
                 "summary": {"noop": false, "aborted": false, "headline": "Compressed: 12 → 4 messages",
                             "token_line": "Approx request size: ~18,240 → ~4,410 tokens", "note": null}}
                """))
        }
        let result = try await mutation.apply(sessionID: "s1", operation: "compress", payload: [:], requestID: "c1")
        let sent = await calls.mutates
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0["operation"]?.stringValue == "compress" && $0["payload"] == .object([:]) })
        #expect(sent.allSatisfy { $0["profile"]?.stringValue == "ops" && $0["request_id"]?.stringValue == "c1" })
        #expect(sent[0]["expected_generation"]?.truncatedIntValue == 3)
        #expect(sent[1]["expected_revision"]?.truncatedIntValue == 7)
        #expect(sent[1]["expected_generation"]?.truncatedIntValue == 4)
        #expect(SessionMutation.Compaction(result: result)
                == SessionMutation.Compaction(result: .object(["summary": .object([
                    "headline": .string("Compressed: 12 → 4 messages")])])))
        #expect(SessionMutation.Compaction(result: result).text == "Compressed: 12 → 4 messages")
        #expect(SessionMutation.Compaction(result: result).changed)
    }

    @Test("What a compaction came to: Hermes's headline and note, and whether anything was removed")
    func compaction() throws {
        func compaction(_ text: String) throws -> SessionMutation.Compaction {
            SessionMutation.Compaction(result: try #require(JSONValue.parse(text)))
        }
        let noop = try compaction("""
            {"session_id": "s1", "operation": "compress", "status": "noop",
             "summary": {"noop": true, "headline": "No changes from compression: 3 messages", "note": null}}
            """)
        #expect(noop.text == "No changes from compression: 3 messages")
        #expect(!noop.changed)
        let aborted = try compaction("""
            {"status": "noop", "summary": {"noop": false, "aborted": true,
             "headline": "Compression aborted: 9 messages preserved",
             "note": "Summary generation failed; no messages were removed."}}
            """)
        #expect(aborted.text == "Compression aborted: 9 messages preserved Summary generation failed; no messages were removed.")
        #expect(!aborted.changed)
        // The older session.compress answers its own shape, with the same summary.
        let legacy = try compaction("""
            {"status": "compressed", "removed": 8, "summary": {"noop": false, "aborted": false,
             "headline": "Compressed: 12 → 4 messages", "note": "  "}}
            """)
        #expect(legacy.text == "Compressed: 12 → 4 messages")
        #expect(legacy.changed)
        let bare = try compaction(#"{"ok": true}"#)
        #expect(bare.text == nil)
        #expect(bare.changed)
    }

    @Test("Compaction's refusals read as words, a busy chat in compacting's own")
    func compactRefusals() {
        func words(_ reason: String) -> String? {
            let error = GatewayRPCError(code: 4001, message: reason, data: .object(["reason": .string(reason)]))
            return (SessionMutation.refusal(error, operation: "compress") as? LocalizedError)?.errorDescription
        }
        #expect(words("session_busy") == "Hermes is still writing a reply in this chat. Compact it when the reply is done.")
        #expect(words("revision_conflict") == "This chat changed on another device. Try again.")
        #expect(words("compression_checkpoint_required")
                == "Hermes's compression settings need a checkpoint first, so this chat wasn't compacted.")
        #expect(words("runtime_coordination_required")
                == "Hermes can't compact this chat from the app while its model runs this way.")
        // A reason the app has no words for never shows its name for code; Details keeps it
        // (docs/errors.md §2.1).
        #expect(words("unsupported_compress_options") == "The gateway rejected the request.")
        // The retired one-call method is no refusal: it stays the gateway's -32601.
        let retired = GatewayRPCError(code: -32601, message: "unknown method: session.compress")
        #expect(SessionMutation.refusal(retired, operation: "compress") as? GatewayRPCError == retired)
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

    @Test("SessionWire model, reasoning and yolo configs match Hermes 1.0 session authority")
    func sessionConfigWire() {
        #expect(
            SessionWire.modelMutationPayload(model: "anthropic/claude-opus-4.6", provider: "openrouter")
                == ["model": .string("anthropic/claude-opus-4.6"), "provider": .string("openrouter")]
        )
        #expect(
            SessionWire.modelMutationPayload(model: "anthropic/claude-opus-4.6", provider: "openrouter", confirmToken: "tok-1")
                == ["model": .string("anthropic/claude-opus-4.6"), "provider": .string("openrouter"), "confirm": .string("tok-1")]
        )
        #expect(SessionWire.modelResetPayload == ["model": .string("reset")])

        let reasoning = SessionWire.reasoningConfig(sessionID: "s1", value: "high", profile: "shopping")
        #expect(reasoning.method == "config.set")
        #expect(reasoning.params == [
            "session_id": .string("s1"), "key": .string("reasoning"),
            "value": .string("high"), "profile": .string("shopping"),
        ])

        let authorityYolo = SessionWire.yoloConfig(sessionID: "s1", on: true, profile: "shopping", sessionAuthority: true)
        #expect(authorityYolo.method == "config.set")
        #expect(authorityYolo.params["scope"] == nil)
        #expect(authorityYolo.params["profile"] == .string("shopping"))
        #expect(authorityYolo.params["value"] == .string("on"))

        let legacyYolo = SessionWire.yoloConfig(sessionID: "s1", on: false, profile: nil, sessionAuthority: false)
        #expect(legacyYolo.params["scope"] == .string("session"))
        #expect(legacyYolo.params["profile"] == nil)
        #expect(legacyYolo.params["value"] == .string("off"))
    }
}

/// `HermesDate.fromISO` reads every timestamp the gateway sends exactly as the formatter it
/// replaced did, to the same `Double`, and refuses what that formatter refused.
struct HermesDateTests {
    static let corpus: [String] = [
        "", "  ", "garbage", "2026-10-13T07:00:00.123Z", "2026-10-12T09:00:01Z", "2026-11-19T09:12:00+00:00",
        "2026-11-19T09:11:58+00:00", "2026-11-19T09:12:00.123456", "2026-11-19T09:12:00.123456+02:00",
        "2026-11-19T09:12:00-05:00", "2026-11-19T09:12:00+0530", "2026-11-19T09:12:00+05", "2026-11-19T09:12:00",
        " 2026-11-19T09:12:00 ", "\t2026-11-19T09:12:00Z\t", "\u{00A0}2026-11-19T09:12:00Z", "\u{2003}2026-11-19T09:12:00.5\u{2003}",
        "2026-11-19 09:12:00", "2026-11-19 09:12:00+00:00", "2026-11-19", "2026-11-19T09:12", "2026-11-19T09:12:00.1Z",
        "2026-11-19T09:12:00.Z", "2026-11-19T09:12:00.9999999Z", "2026-11-19T09:12:00.123456789012Z",
        "2026-11-19T23:59:59.999-00:00", "2026-11-19T09:12:00.5-03:30", "2026-11-19T09:12:00.123+00:00",
        "2026-02-30T09:12:00Z", "2026-11-19T25:12:00Z", "2026-11-19T09:60:00Z", "2026-11-19T09:12:60Z",
        "2026-11-19T09:12:00z", "2026-11-19t09:12:00Z", "20261119T091200Z", "2026-11-19T09:12:00GMT",
        "2026-11-19T09:12:00 +00:00", "2026.11.19T09:12:00Z", "2026-11-19T09:12:00.12.34Z", "1970-01-01T00:00:00Z",
        "0001-01-01T00:00:00Z", "2026-11-19T09:12:00Zjunk", "2026-11-19T09:12:00+00:00junk", "2026-11-19T0٩:12:00Z",
        "2024-02-29T12:00:00Z", "2026-02-29T12:00:00Z", "2000-02-29T00:00:00.000001Z", "2100-02-29T00:00:00Z",
        "2026-04-31T00:00:00Z", "2026-13-01T00:00:00Z", "2026-00-10T00:00:00Z", "2026-11-00T00:00:00Z",
        "2026-11-19T09:12:00+14:00", "2026-11-19T09:12:00+23:59", "2026-11-19T09:12:00+24:00", "2026-11-19T09:12:00+05:60",
        "2026-11-19T09:12:00-00:30", "2026-11-19T09:12:00.123456+05:45", "1969-12-31T23:59:59.999Z",
        "1899-12-31T23:59:59Z", "1900-01-01T00:00:00Z", "2026-12-31T23:59:59.999999Z", "9999-12-31T23:59:59Z",
        "2026-11-19T09:12:00.123-", "2026-11-19T09:12:00+05:3", "2026-11-19T09:12:00+05:300",
    ]

    /// Timestamps in the shape gateways send, spread over two centuries, offsets and fractions.
    static let generated: [String] = {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        let suffixes = ["", "Z", "+00:00", "+02:00", "-05:00", "+05:30", "-09:45", "+14:00", "-12:00"]
        return (0..<600).map { _ in
            let year = 1900 + next(200), month = 1 + next(12), day = 1 + next(28)
            var text = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", year, month, day, next(24), next(60), next(60))
            switch next(4) {
            case 0: break
            case 1: text += String(format: ".%06d", next(1_000_000))
            case 2: text += String(format: ".%03d", next(1_000))
            default: text += "." + String(next(10))
            }
            return text + suffixes[next(suffixes.count)]
        }
    }()

    @Test("Every format reads to the same instant as before, and the same ones are refused")
    func parityWithTheFormatterItReplaced() {
        for text in Self.corpus + Self.generated {
            let before = Self.formatterParse(text)
            let now = HermesDate.fromISO(text)
            #expect(now?.timeIntervalSince1970 == before?.timeIntervalSince1970, "\(text.debugDescription)")
        }
        #expect(HermesDate.fromISO(nil) == nil)
    }

    @Test("Offsets, Z and naive times land on the instant they name")
    func instants() {
        #expect(HermesDate.fromISO("2026-11-19T09:12:00Z")?.timeIntervalSince1970 == 1_795_079_520)
        #expect(HermesDate.fromISO("2026-11-19T09:12:00") == HermesDate.fromISO("2026-11-19T09:12:00+00:00"))
        #expect(HermesDate.fromISO("2026-11-19T11:12:00+02:00") == HermesDate.fromISO("2026-11-19T09:12:00Z"))
        #expect(HermesDate.fromISO("2026-11-19T04:12:00-05:00") == HermesDate.fromISO("2026-11-19T09:12:00Z"))
        #expect(HermesDate.fromISO("2026-11-19T09:12:00.123456")?.timeIntervalSince1970 == 1_795_079_520.123)
        #expect(HermesDate.fromISO("2026-11-19T09:12:00.5Z")?.timeIntervalSince1970 == 1_795_079_520.5)
        #expect(HermesDate.fromISO("2026-11-19T25:12:00Z") == nil)
    }

    /// How `fromISO` read timestamps before: a fresh `ISO8601DateFormatter` per call.
    static func formatterParse(_ text: String) -> Date? {
        var text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        if let dot = text.firstIndex(of: "."), let timeStart = text.firstIndex(of: "T"), dot > timeStart {
            let digitsEnd = text[text.index(after: dot)...].firstIndex { !$0.isNumber } ?? text.endIndex
            let millis = String((text[text.index(after: dot)..<digitsEnd] + "000").prefix(3))
            text.replaceSubrange(dot..<digitsEnd, with: "." + millis)
        }
        let time = text.firstIndex(of: "T").map { text[$0...] }
        let hasOffset = time.map { $0.contains("+") || $0.dropFirst().contains("-") } ?? false
        if !text.contains("Z"), !hasOffset { text += "Z" }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = text.contains(".") ? [.withInternetDateTime, .withFractionalSeconds] : [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// How long 1,000 gateway timestamps take to read. Slow to be meaningful in debug, so it runs only
/// when asked, in release:
///
///     HERMES_PERF_TIMING=1 swift test -c release -Xswiftc -enable-testing --filter HermesDateTiming
@Suite("HermesDate timing", .enabled(if: ProcessInfo.processInfo.environment["HERMES_PERF_TIMING"] != nil))
struct HermesDateTimingTests {
    @Test func aThousandTimestamps() {
        let stamps = (0..<1_000).map { index in
            String(format: "2026-11-%02dT%02d:%02d:%02d.%06d+00:00", index % 28 + 1, index % 24, index % 60, index * 7 % 60, index * 997)
        }
        func best(_ parse: (String) -> Date?) -> Double {
            (0..<7).map { _ in
                let start = ContinuousClock.now
                #expect(stamps.allSatisfy { parse($0) != nil })
                let elapsed = ContinuousClock.now - start
                return Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1e3
            }.min() ?? .infinity
        }
        let before = best(HermesDateTests.formatterParse)
        let now = best(HermesDate.fromISO)
        print("HermesDate.fromISO, 1,000 timestamps: \(now) ms (formatter per call: \(before) ms)")
        #expect(now <= 1.0)
    }
}
