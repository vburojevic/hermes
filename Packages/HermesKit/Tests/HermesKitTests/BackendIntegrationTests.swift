import Foundation
import Testing
@testable import HermesKit

/// Runs against `Tools/mock-hermes/backend.py` when `HERMES_MOCK_BACKEND` is set
/// (e.g. `HERMES_MOCK_BACKEND=http://127.0.0.1:19119 swift test`), started as Hermes Agent 0.23.4
/// (`--hermes-version 0.23.4 --session-authority`) so both approval shapes are tested.
@Suite("Mock backend round trip", .enabled(if: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND"] != nil))
struct BackendIntegrationTests {
    private var baseURL: URL { URL(string: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND"]!)! }

    private func connect() async throws -> (BackendClient, GatewaySocket) {
        let client = BackendClient(baseURL: baseURL, credential: nil, localTokenProvider: nil)
        _ = try await client.discoverSessionToken()
        let socket = GatewaySocket(url: try await client.gatewaySocketURL())
        try await socket.connect()
        return (client, socket)
    }

    private func submit(_ submit: PromptSubmitContract, on socket: GatewaySocket) async throws -> JSONValue {
        try await socket.request("prompt.submit", submit.params(sessionAuthority: await socket.sessionAuthority))
    }

    /// The mock with `--session-authority` takes a message only with its submission id, the same id
    /// again is the same admission, and only from a socket that created or resumed the chat; without
    /// it, an unknown key is refused as Hermes does (4000).
    @Test func promptSubmitMatchesTheDispatcher() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        let created = try await socket.request("session.create", ["profile": .string("default"), "title": .string("scratch")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let message = PromptSubmitContract(sessionID: runtime, text: "Hello", queued: false)
        if await socket.sessionAuthority {
            let bare = await #expect(throws: GatewayRPCError.self) {
                try await socket.request("prompt.submit", message.params(sessionAuthority: false))
            }
            #expect(bare?.code == 4001)
            #expect(bare?.refusalReason == "invalid_params")
            let first = try await submit(message, on: socket)
            let again = try await submit(message, on: socket)
            #expect(first["admission_id"] != nil)
            #expect(first["status"]?.stringValue == "queued")  // an idle chat's receipt too
            #expect(again["admission_id"] == first["admission_id"])
            // Another socket holds none of this one's chats until it resumes one.
            let (_, other) = try await connect()
            defer { Task { await other.close() } }
            var next = PromptSubmitContract(sessionID: runtime, text: "Again")
            let unresumed = await #expect(throws: GatewayRPCError.self) { try await submit(next, on: other) }
            #expect(unresumed?.refusalReason == "permission_denied")
            // A photo upload is refused the same way, so the send resumes for it too.
            let upload = await #expect(throws: GatewayRPCError.self) {
                try await other.request("image.attach_bytes", ["session_id": .string(runtime), "content_base64": .string("AA=="), "filename": .string("image-1.jpg")])
            }
            #expect(upload.map(PromptSubmitContract.isStaleSession) == true)
            let stored = try #require(created["stored_session_id"]?.stringValue)
            let resumed = try await other.request("session.resume", ["session_id": .string(stored), "profile": .string("default")])
            next.sessionID = try #require(resumed["session_id"]?.stringValue)
            #expect(try await submit(next, on: other)["admission_id"] != nil)
        } else {
            var params = message.params(sessionAuthority: false)
            params["submission_id"] = .string(message.submissionID)
            let unknown = await #expect(throws: GatewayRPCError.self) {
                try await socket.request("prompt.submit", params)
            }
            #expect(unknown?.code == 4000)
            _ = try await submit(message, on: socket)
        }
    }

    @Test func rosterAndTranscript() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        #expect(try await client.status().authRequired == false)

        let result = try await socket.request("profiles.list", [:])
        guard case .array(let rows)? = result["profiles"] else {
            Issue.record("no profiles")
            return
        }
        let bots = rows.map(BotProfile.init(json:))
        #expect(bots.map(\.title).contains("Research Buddy"))
        let researcher = try #require(bots.first { $0.name == "researcher" })
        let chat = try #require(researcher.canonicalSession)
        let transcript = try await client.transcript(storedSessionID: chat.resolvedID, profile: researcher.name)
        #expect(transcript.messages.count >= 4)

        let asset = try await socket.request("profiles.get_asset", ["name": .string("ops"), "asset": .string("avatar")])
        #expect(asset["data"]?.stringValue?.hasPrefix("data:image/png;base64,") == true)
    }

    /// A turn the mock loses never settles, so the wait is bounded: the test fails in a minute
    /// instead of holding the run until something outside it gives up.
    @Test(.timeLimit(.minutes(1))) func botChatTurnStreamsAndSettles() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        let list = try await socket.request("session.list", ["profile": .string("writer"), "title": .string(botChatTitle), "include_hidden": .bool(true)])
        guard case .array(let sessions)? = list["sessions"], let stored = sessions.first?["id"]?.stringValue else {
            Issue.record("no Bot Chat")
            return
        }
        let resumed = try await socket.request("session.resume", ["session_id": .string(stored), "profile": .string("writer"), "omit_messages": .bool(true)])
        let runtime = try #require(resumed["session_id"]?.stringValue)

        let messages = await socket.messages()
        let prompt = PromptSubmitContract(sessionID: runtime, text: "What's new?", queued: false, profile: "writer")
        if await socket.sessionAuthority {
            let unscoped = await #expect(throws: GatewayRPCError.self) {
                try await submit(PromptSubmitContract(sessionID: runtime, text: prompt.text), on: socket)
            }
            #expect(unscoped?.refusalReason == "permission_denied")
        }
        _ = try await submit(prompt, on: socket)
        var live = LiveTurn(id: "t", sessionID: runtime)
        var settled = false
        for await message in messages {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime else { continue }
            for decoded in GatewayTurnDecoder.decode(event) {
                if decoded.event == .settled { settled = true }
                live.apply(decoded)
            }
            if settled { break }
        }
        #expect(live.turn.state == .complete)
        #expect(live.turn.answer.contains("Here's what I found"))
        #expect(!live.turn.reasoningText.isEmpty)
        #expect(live.turn.steps.contains { if case .tool(let tool) = $0 { tool.status == .succeeded && tool.callID != nil } else { false } })
    }

    /// Hermes Agent 0.23 replays a session's events only to a catch-up in the epoch they were sent
    /// in (`docs/chat.md` §2, gateway/session_events.py). The cursor's call replays what came after
    /// it; once the replay is released, the old epoch's cursor gets no events and a new epoch, and the
    /// chat reloads its stored rows. It needs the mock started as 0.23.4.
    @Test(.timeLimit(.minutes(1))) func aCatchUpReplaysInItsEpochAndAStaleOneIsAGap() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        guard await socket.sessionAuthority else {
            Issue.record("The mock backend runs without the session authority: start it with --hermes-version 0.23.4 --session-authority")
            return
        }
        let created = try await socket.request("session.create", ["profile": .string("writer"), "title": .string("scratch")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let messages = await socket.messages()
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "What's new?", queued: false, profile: "writer"), on: socket)
        var cursor = ReplayCursor()
        var seen: [Int] = []
        for await message in messages {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime else { continue }
            #expect(event.replayEpoch != nil)
            if cursor.admit(event), let seq = event.seq { seen.append(seq) }
            if GatewayTurnDecoder.decode(event).contains(where: { $0.event == .settled }) { break }
        }
        let epoch = try #require(cursor.epoch)
        #expect(seen.count > 2)

        // A chat that saw the first half catches up on the rest, in the same epoch.
        let half = seen[seen.count / 2]
        let behind = ReplayCursor(seq: half, epoch: epoch)
        let answer = try await socket.request("session.events.since", behind.sinceParams(sessionID: runtime))
        let replay = try #require(EventReplay(answer, runtime: runtime, sentEpoch: epoch))
        #expect(!replay.truncated)
        #expect(replay.events.compactMap(\.seq) == seen.filter { $0 > half })
        #expect(replay.epoch == epoch)

        // The same call without the epoch, as the app made it before, gets nothing on 0.23.
        let unnamed = try await socket.request("session.events.since", ["session_id": .string(runtime), "last_seen": .number(Double(half))])
        #expect(try #require(EventReplay(unnamed, runtime: runtime)).truncated)

        _ = try await client.rest("api/mock/release-replay", method: "POST", body: .object(["session_id": .string(runtime)]))
        let stale = try await socket.request("session.events.since", behind.sinceParams(sessionID: runtime))
        let gap = try #require(EventReplay(stale, runtime: runtime, sentEpoch: epoch))
        #expect(gap.truncated)
        #expect(gap.events.isEmpty)
        #expect(gap.epoch != nil && gap.epoch != epoch)
        var live = LiveTurn(id: "t", sessionID: runtime)
        live.note(gap)
        #expect(live.needsReload)
    }

    /// Sends a session prompt's answer and says how it went, as the chat reads it.
    private func send(_ call: SessionPromptCall, on socket: GatewaySocket) async -> SessionPromptOutcome {
        do {
            return SessionPrompts.outcome(result: try await socket.request(call.method, call.params))
        } catch {
            return SessionPrompts.outcome(error: error)
        }
    }

    /// On the session authority a staged photo goes only with the prompt that names it
    /// (`gateway/session_ingress_media.py` `admit_attachments`), so a message held behind a running
    /// turn keeps its own photo, and the turn already running never takes it. It needs the mock
    /// started as 0.23.4.
    @Test(.timeLimit(.minutes(1))) func authorityQueueKeepsThePhotoWithItsOwnPrompt() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        guard await socket.sessionAuthority else {
            Issue.record("The mock backend runs without the session authority: start it with --hermes-version 0.23.4 --session-authority")
            return
        }
        let created = try await socket.request("session.create", [
            "profile": .string("default"), "title": .string("Media scratch"), "hidden": .bool(true),
        ])
        let stored = try #require(created["stored_session_id"]?.stringValue)
        let runtime = try #require(created["session_id"]?.stringValue)
        let events = await socket.messages()
        var iterator = events.makeAsyncIterator()
        let upload = try await socket.request("image.attach_bytes", [
            "session_id": .string(runtime), "filename": .string("photo.jpg"), "content_base64": .string("/9j/"),
        ])
        var images = StagedImages()
        images.staged(upload)
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "slow: no media"), on: socket)
        while let message = await iterator.next() {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime, event.type == "message.start" else { continue }
            break
        }
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "queued media", images: images), on: socket)
        let waiting = try await socket.request("session.resume", ["session_id": .string(stored)])
        #expect(waiting["queued"] == nil)
        #expect(GatewayQueue.queuedPrompt(in: waiting) == "queued media")
        var completed = 0
        while let message = await iterator.next() {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime, event.type == "message.complete" else { continue }
            completed += 1
            if completed == 2 { break }
        }
        #expect(completed == 2)
        let snapshot = try await socket.request("session.resume", ["session_id": .string(stored)])
        guard case .array(let rows)? = snapshot["messages"] else { Issue.record("No stored rows"); return }
        let content = rows.compactMap { $0["content"]?.stringValue }
        let path = try #require(upload["path"]?.stringValue)
        #expect(content.contains("slow: no media"))
        #expect(content.contains { $0.contains("queued media") && $0.contains(path) })
    }

    /// On the session authority Stop names the running turn's execution and Hermes keeps its queue
    /// (`gateway/session_authority.py` `interrupt`): a Stop naming none, or another turn, is refused
    /// and the turn goes on; the one naming it stops that turn, and the message queued behind it
    /// still runs, as the next execution. It needs the mock started as 0.23.4.
    @Test(.timeLimit(.minutes(1))) func authorityStopFencesTheGenerationAndKeepsQueuedWork() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        guard await socket.sessionAuthority else {
            Issue.record("The mock backend runs without the session authority: start it with --hermes-version 0.23.4 --session-authority")
            return
        }
        let created = try await socket.request("session.create", [
            "profile": .string("default"), "title": .string("Stop scratch"), "hidden": .bool(true),
        ])
        let stored = try #require(created["stored_session_id"]?.stringValue)
        let runtime = try #require(created["session_id"]?.stringValue)
        let events = await socket.messages()
        var iterator = events.makeAsyncIterator()
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "marathon before Stop"), on: socket)
        var started: GatewayEvent?
        while let message = await iterator.next() {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime, event.type == "message.start" else { continue }
            started = event
            break
        }
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "queued after Stop"), on: socket)
        let waiting = try await socket.request("session.resume", ["session_id": .string(stored), "omit_messages": .bool(true)])
        #expect(GatewayQueue.queuedPrompt(in: waiting) == "queued after Stop")

        // The Stop the app sent before: the session alone names no execution.
        let bare = await #expect(throws: GatewayRPCError.self) {
            try await socket.request("session.interrupt", ["session_id": .string(runtime)])
        }
        #expect(bare?.refusalReason == "stale_generation")
        let generation = try #require(started?.executionGeneration)
        #expect(waiting["execution_generation"]?.truncatedIntValue == generation)
        let stale = await #expect(throws: GatewayRPCError.self) {
            try await socket.interrupt(sessionID: runtime, profile: nil, generation: generation - 1)
        }
        #expect(stale?.refusalReason == "stale_generation")
        let nobody = await #expect(throws: GatewayRPCError.self) {
            try await socket.interrupt(sessionID: runtime, profile: "nobody", generation: generation)
        }
        #expect(nobody?.refusalReason == "profile_mismatch")

        #expect(try await socket.interrupt(sessionID: runtime, profile: "default", generation: generation))
        var endings: [String] = []
        var next: GatewayEvent?
        while let message = await iterator.next() {
            guard case .frame(.event(let event)) = message, event.sessionID == runtime else { continue }
            if event.type == "message.start" { next = event }
            guard event.type == "message.complete", let status = event.payload["status"]?.stringValue else { continue }
            endings.append(status)
            if endings.count == 2 { break }
        }
        #expect(endings == ["interrupted", "complete"])
        #expect(next?.executionGeneration == generation + 1)
        let snapshot = try await socket.request("session.resume", ["session_id": .string(stored)])
        guard case .array(let rows)? = snapshot["messages"] else { Issue.record("No stored rows"); return }
        let users = rows.filter { $0["role"]?.stringValue == "user" }.compactMap { $0["content"]?.stringValue }
        #expect(users.first == "marathon before Stop")
        #expect(users.contains("queued after Stop"))
        #expect(rows.last?["role"]?.stringValue == "assistant")
    }

    /// The chat is a Bot's (the writer's profile), so the backend runs the turn and asks for the
    /// approval itself, here as the server request gateways before Hermes Agent 0.23 send ("older"
    /// in the message asks the mock for that shape when it runs as 0.23).
    @Test func approvalsAreServerRequests() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        let created = try await socket.request("session.create", ["profile": .string("writer"), "title": .string("scratch")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let messages = await socket.messages()
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "please approve the older cleanup", queued: false, profile: "writer"), on: socket)
        var answer = ""
        for await message in messages {
            switch message {
            case .frame(.request(let request)):
                let approval = try #require(GatewayTurnDecoder.approval(from: request))
                #expect(approval.command?.contains("rm -rf") == true)
                await socket.respond(to: request.id, result: .object(["choice": .string("once"), "all": .bool(false)]))
            case .frame(.event(let event)) where event.sessionID == runtime:
                if event.type == "message.complete" { answer = event.payload["text"]?.stringValue ?? "" }
                if event.type == "session.info", event.payload["running"]?.boolValue == false { break }
                continue
            default:
                continue
            }
            if !answer.isEmpty { break }
        }
        #expect(answer.contains("approved: `once`"))
    }

    /// Hermes Agent 0.23's session authority asks with an `approval.request` event instead and takes
    /// the answer as `approval.respond` with exactly four keys (`docs/chat.md` §2). A second answer,
    /// and one after the turn ended, settle quietly. It needs the mock started as 0.23.4.
    @Test func approvalsAreSessionEvents() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        // A mock without the session authority never asks this way, so passing would prove nothing.
        guard await socket.sessionAuthority else {
            Issue.record("The mock backend runs without the session authority: start it with --hermes-version 0.23.4 --session-authority")
            return
        }
        let created = try await socket.request("session.create", ["profile": .string("writer"), "title": .string("scratch")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let messages = await socket.messages()
        _ = try await submit(PromptSubmitContract(sessionID: runtime, text: "please approve the cleanup", queued: false, profile: "writer"), on: socket)
        var book = SessionPrompts()
        var sent: SessionPromptCall?
        var answer = ""
        for await message in messages {
            switch message {
            case .frame(.request(let request)):
                Issue.record("a 0.23 gateway asked with a server request: \(request.method)")
            case .frame(.event(let event)) where event.sessionID == runtime:
                if case .asked(let prompt)? = SessionPromptEvent(event), case .approval(let approval)? = book.ask(prompt) {
                    #expect(approval.command?.contains("rm -rf") == true)
                    let answered = book.answer(prompt.promptID, result: .object(["choice": .string("once"), "all": .bool(false)]), sessionID: runtime)
                    let call = try #require(answered)
                    #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "choice"])
                    #expect(await send(call, on: socket) == .resolved)
                    #expect(await send(call, on: socket) == .answeredElsewhere)
                    sent = call
                }
                if event.type == "message.complete" { answer = event.payload["text"]?.stringValue ?? "" }
            default:
                continue
            }
            if !answer.isEmpty { break }
        }
        #expect(answer.contains("approved: `once`"))
        // The turn is over, so its generation is stale: Hermes stopped waiting.
        let call = try #require(sent)
        #expect(await send(call, on: socket) == .stoppedWaiting)
    }

    /// The person's answer to a Bot's question is stored with it, as Hermes stores the clarify call
    /// and its result, so it reads back next to the question after a reload
    /// (`docs/quick-actions.md` §1): a pick, then words written instead of one. The chat is a Bot's
    /// (the writer's profile), so the backend stores it and reads it back.
    @Test func answersToQuestionsAreStoredWithThem() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        let created = try await socket.request("session.create", ["profile": .string("writer"), "title": .string("questions")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let stored = try #require(created["stored_session_id"]?.stringValue)

        func ask(_ text: String, answer: JSONValue) async throws {
            let messages = await socket.messages()
            _ = try await submit(PromptSubmitContract(sessionID: runtime, text: text, queued: false, profile: "writer"), on: socket)
            var book = SessionPrompts()
            for await message in messages {
                switch message {
                case .frame(.request(let request)) where request.method == "clarify":
                    await socket.respond(to: request.id, result: answer)
                case .frame(.event(let event)) where event.sessionID == runtime:
                    if event.type == "message.complete" { return }
                    // Hermes Agent 0.23 asks each question as a `clarify.request` event, answered by its id.
                    guard case .asked(let prompt)? = SessionPromptEvent(event), book.ask(prompt) != nil,
                          case .object(let given)? = answer["answers"], let value = given.values.first else { continue }
                    let answered = book.answer(prompt.promptID, result: .object(["answers": .object([prompt.promptID: value])]), sessionID: runtime)
                    let call = try #require(answered)
                    #expect(await send(call, on: socket) == .resolved)
                default:
                    continue
                }
            }
        }
        try await ask("clarify dose", answer: .object(["answers": .object(["dose": .string("2 with dinner")])]))
        try await ask("clarify open", answer: .object(["answers": .object(["skip": .string("Sports, unless it's the final")])]))

        let transcript = try await client.transcript(storedSessionID: stored, profile: "writer")
        let questions = TranscriptBuilder.build(transcript.messages).flatMap { item -> [SettledQuestion] in
            if case .assistant(let turn) = item { turn.questions } else { [] }
        }
        #expect(questions.map(\.outcome) == [.answered, .answered])
        #expect(questions.first?.parts.first?.answer == .given(picks: ["2 with dinner"], words: nil))
        #expect(questions.first?.parts.first?.choices == ["1 with breakfast", "1 with dinner", "2 with dinner"])
        #expect(questions.last?.parts.first?.answer == .given(picks: [], words: "Sports, unless it's the final"))
    }

    /// Answering from a notification (`docs/notifications.md` §3): the phone opens a socket of its
    /// own, resumes the chat the notice names and answers in the shape the snapshot asked in
    /// (`NotificationAnswer`), as `PushResponder` does. On Hermes Agent 0.23 the older
    /// `approval.respond {session_id, choice, request_id}` is refused; the prompt's four keys go
    /// through, and a chat that asked the older way is still answered the older way. It needs the
    /// mock started as 0.23.4.
    @Test(.timeLimit(.minutes(1))) func notificationAnswersKeepTheirPromptsShape() async throws {
        let (_, chat) = try await connect()
        defer { Task { await chat.close() } }
        guard await chat.sessionAuthority else {
            Issue.record("The mock backend runs without the session authority: start it with --hermes-version 0.23.4 --session-authority")
            return
        }
        let created = try await chat.request("session.create", ["profile": .string("writer"), "title": .string("notified")])
        let runtime = try #require(created["session_id"]?.stringValue)
        let stored = try #require(created["stored_session_id"]?.stringValue)

        /// What a notification action sends: a socket of its own, the chat resumed, then the answer.
        func phone(_ build: (JSONValue) -> NotificationAnswer) async throws -> (NotificationAnswer, SessionPromptOutcome) {
            let (_, phone) = try await connect()
            defer { Task { await phone.close() } }
            let snapshot = try await phone.request("session.resume", ["session_id": .string(stored), "profile": .string("writer"), "omit_messages": .bool(true)])
            let answer = build(snapshot)
            switch answer {
            case .prompt(let call): return (answer, await send(call, on: phone))
            case .request(let method, let params): return (answer, answer.outcome(result: try await phone.request(method, params)))
            case .gone: return (answer, .answeredElsewhere)
            }
        }
        /// Runs a turn and answers what it asks from the phone; the reply it ends with.
        func turn(_ text: String, answering: (_ id: String, _ question: String?) async throws -> Void) async throws -> String {
            let messages = await chat.messages()
            _ = try await submit(PromptSubmitContract(sessionID: runtime, text: text, queued: false), on: chat)
            for await message in messages {
                switch message {
                case .frame(.request(let request)):
                    // The older shape: the notice names the approval's own request id.
                    let approval = try #require(GatewayTurnDecoder.approval(from: request))
                    try await answering(try #require(approval.requestID), nil)
                case .frame(.event(let event)) where event.sessionID == runtime:
                    if case .asked(let prompt)? = SessionPromptEvent(event) { try await answering(prompt.promptID, prompt.question) }
                    if event.type == "message.complete" { return event.payload["text"]?.stringValue ?? "" }
                default:
                    continue
                }
            }
            return ""
        }
        let fourKeys: Set<String> = ["session_id", "execution_generation", "prompt_id", "choice"]

        // Allow Once. The shape the app sent before is refused first, as 0.23 refuses it.
        let allowed = try await turn("please approve the cleanup") { id, _ in
            let (_, older) = try await connect()
            defer { Task { await older.close() } }
            let refused = await #expect(throws: GatewayRPCError.self) {
                try await older.request("approval.respond", ["session_id": .string(stored), "choice": .string("once"), "request_id": .string(id)])
            }
            #expect(refused?.code == 4001)
            #expect(refused?.refusalReason == "invalid_params")
            let (answer, outcome) = try await phone { .approval(requestID: id, choice: .once, sessionID: stored, snapshot: $0) }
            guard case .prompt(let call) = answer else { Issue.record("not the prompt's call: \(answer)"); return }
            #expect(call.method == "approval.respond")
            #expect(Set(call.params.keys) == fourKeys)
            #expect(call.params["session_id"]?.stringValue == runtime)
            #expect(outcome == .resolved)
            // Answered again (another device got there first): Hermes no longer waits on it.
            #expect(await send(call, on: chat) == .answeredElsewhere)
        }
        #expect(allowed.contains("approved: `once`"))

        let denied = try await turn("please approve the cleanup") { id, _ in
            let (answer, outcome) = try await phone { .approval(requestID: id, choice: .deny, sessionID: stored, snapshot: $0) }
            guard case .prompt(let call) = answer else { Issue.record("not the prompt's call: \(answer)"); return }
            #expect(Set(call.params.keys) == fourKeys)
            #expect(call.params["choice"]?.stringValue == "deny")
            #expect(outcome == .resolved)
        }
        #expect(denied.contains("didn't delete"))

        // A question choice, found by the question's words.
        _ = try await turn("clarify dose") { _, question in
            let words = try #require(question)
            let (answer, outcome) = try await phone { .question(wanted: words, answer: "2 with dinner", sessionID: stored, snapshot: $0) }
            guard case .prompt(let call) = answer else { Issue.record("not the prompt's call: \(answer)"); return }
            #expect(call.method == "clarify.respond")
            #expect(Set(call.params.keys) == ["session_id", "execution_generation", "prompt_id", "answer"])
            #expect(call.params["answer"]?.stringValue == "2 with dinner")
            #expect(outcome == .resolved)
        }

        // A chat that asked the older way keeps that shape.
        let older = try await turn("please approve the older cleanup") { id, _ in
            let (answer, outcome) = try await phone { .approval(requestID: id, choice: .once, sessionID: stored, snapshot: $0) }
            guard case .request(let method, let params) = answer else { Issue.record("not the older call: \(answer)"); return }
            #expect(method == "approval.respond")
            #expect(Set(params.keys) == ["session_id", "choice", "request_id"])
            #expect(outcome == .resolved)
        }
        #expect(older.contains("approved: `once`"))
    }

    @Test func routinesRoundTrip() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        let added = try await socket.request("cron.manage", [
            "action": .string("add"), "profile": .string("writer"), "name": .string("[bot:writer] Tea reminder"),
            "schedule": .string("in 30m"), "prompt": .string("Remind me to drink tea"), "deliver": .string("bot-chat"),
        ])
        let id = try #require(added["job_id"]?.stringValue)
        let listed = try await socket.request("cron.manage", ["action": .string("list"), "profile": .string("writer"), "include_disabled": .bool(true)])
        guard case .array(let jobs)? = listed["jobs"] else {
            Issue.record("no jobs")
            return
        }
        let routines = jobs.compactMap(BotRoutine.init(json:))
        #expect(routines.contains { $0.id == id && $0.title == "Tea reminder" && $0.deliversToBotChat })
        _ = try await socket.request("cron.manage", ["action": .string("remove"), "profile": .string("writer"), "name": .string(id)])
    }

    /// Fenced edits by default; the mock's `--plain-edits` is Hermes without them (2026-10-16).
    @Test func readMarksRoundTrip() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        let result = try await socket.request("profiles.list", [:])
        guard case .array(let rows)? = result["profiles"] else {
            Issue.record("no profiles")
            return
        }
        let bot = try #require(rows.map(BotProfile.init(json:)).first { $0.name == "researcher" })
        let chat = try #require(bot.canonicalSession)
        let before = Date.now.addingTimeInterval(-1)
        try await client.markRead(storedSessionID: chat.resolvedID, profile: bot.name)
        let read = try #require(try await client.readMark(storedSessionID: chat.resolvedID, profile: bot.name).readUntil)
        #expect(read >= before)
        // Mark as Unread is a 0 on every device; reading it again stamps it.
        try await client.markUnread(storedSessionID: chat.resolvedID, profile: bot.name)
        #expect(try await client.readMark(storedSessionID: chat.resolvedID, profile: bot.name) == .markedUnread)
        try await client.markRead(storedSessionID: chat.resolvedID, profile: bot.name)
        #expect(try await client.readMark(storedSessionID: chat.resolvedID, profile: bot.name).readUntil != nil)
    }

    /// A Bot's other chat is renamed through its stored row, since the session authority has no
    /// `session.title` (`docs/bots-groups-skills.md` §1.2b).
    @Test func renamesAChatThroughItsStoredRow() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        let created = try await socket.request("session.create", ["profile": .string("researcher")])
        let stored = try #require(created["stored_session_id"]?.stringValue)
        try await client.setTitle("Speculative decoding intro", storedSessionID: stored, profile: "researcher")
        #expect(try await client.sessionTitle(storedSessionID: stored, profile: "researcher") == "Speculative decoding intro")
        await #expect(throws: BackendClient.Failure.self) {
            try await client.setTitle("Nope", storedSessionID: "no-such-chat", profile: "researcher")
        }
    }

    @Test func badTokenIsRejected() async throws {
        let socket = GatewaySocket(url: URL(string: baseURL.absoluteString.replacingOccurrences(of: "http", with: "ws") + "/api/ws?token=wrong")!)
        await #expect(throws: (any Error).self) { try await socket.connect() }
    }

    /// The app's plugins (`docs/plugins.md` §2) with the mock's `--gateway-port` (it plays
    /// `plugins.manage`): found missing per profile, installed pinned, refused twice without
    /// `force`, and `/app-push` answering once the root has it.
    @Test func appPluginsInstallInEveryProfile() async throws {
        let (client, socket) = try await connect()
        defer { Task { await socket.close() } }
        _ = try await client.rest("api/mock/app-plugins", method: "POST", body: .object(["state": .string("missing")]))
        let push = AppPushClient { try await socket.request($0, $1) }
        await #expect(throws: AppPushClient.Failure.notInstalled) { _ = try await push.status(deviceID: "dev-test") }

        _ = try await client.rest("api/mock/app-plugins", method: "POST", body: .object(["state": .string("partial")]))
        let profiles = try await socket.request("profiles.list")["profiles"].items.compactMap { $0["name"]?.stringValue }
        let transport: ConnectionsClient.Transport = { try await socket.request($0, $1) }
        let survey = await AppPluginsSurvey.read(profiles: profiles, gateway: "Studio") { try await ConnectionsClient(profile: $0, transport: transport).plugins() }
        #expect(Set(survey.plan().map(\.profile)) == ["writer", "scout"])
        #expect(survey.failures.isEmpty)

        for step in survey.plan() {
            let result = try await ConnectionsClient(profile: step.profile, transport: transport).install(step.plugin, replacing: step.replaces)
            #expect(result.ok && result.plugin?.pinnedSHA == step.plugin.ref)
        }
        let after = await AppPluginsSurvey.read(profiles: profiles, gateway: "Studio") { try await ConnectionsClient(profile: $0, transport: transport).plugins() }
        #expect(after.isCurrent)

        let writer = ConnectionsClient(profile: "writer", transport: transport)
        await #expect(throws: GatewayRPCError.self) { _ = try await writer.install(.push, replacing: false) }
        await #expect(throws: GatewayRPCError.self) { _ = try await writer.installPlugin(repo: AppPlugin.push.repo, ref: "d6f892e") }
        await #expect(throws: GatewayRPCError.self) { _ = try await ConnectionsClient(profile: "nobody", transport: transport).plugins() }
        #expect(try await writer.install(.push, replacing: true).ok)

        #expect(try await push.status(deviceID: "dev-test").version != nil)

        // Turned off in the root: no /app-push until the person's Turn On toggles it back on.
        _ = try await client.rest("api/mock/app-plugins", method: "POST", body: .object(["state": .string("off")]))
        await #expect(throws: AppPushClient.Failure.notInstalled) { _ = try await push.status(deviceID: "dev-test") }
        let off = await AppPluginsSurvey.read(profiles: profiles, gateway: "Studio") { try await ConnectionsClient(profile: $0, transport: transport).plugins() }
        #expect(off.plan().isEmpty)
        let turnOn = try #require(off.fixes.first)
        #expect(turnOn.action == .turnOn && turnOn.profile == "default" && turnOn.plugin == .push)
        #expect(try await ConnectionsClient(profile: turnOn.profile, transport: transport).apply(turnOn).ok)
        #expect(try await push.status(deviceID: "dev-test").version != nil)

        try await client.restartGateway()
        _ = try await client.rest("api/mock/app-plugins", method: "POST", body: .object(["state": .string("current")]))
    }

    /// A plugin command without a chat of its own (`docs/notifications.md` §1.2): the session
    /// authority refuses it without a session of the profile it names, so the socket runs it in that
    /// profile's Bot Chat; the legacy dispatcher gets it as it always did. Both answer it.
    @Test func aCommandWithoutAChatRunsOnBoth() async throws {
        let (_, socket) = try await connect()
        defer { Task { await socket.close() } }
        let pending: [String: JSONValue] = ["name": .string("memory"), "arg": .string("pending")]
        #expect(try await socket.request("command.dispatch", pending)["type"]?.stringValue == "exec")
        var scout = pending
        scout["profile"] = .string("scout")
        // Several at once share one lookup per profile.
        async let first = socket.request("command.dispatch", scout)
        async let second = socket.request("command.dispatch", scout)
        #expect(try await [first, second].map { $0["type"]?.stringValue } == ["exec", "exec"])
        guard await socket.sessionAuthority else { return }
        // A chat's own command keeps its chat, and a session that isn't there is refused.
        var stray = pending
        stray["session_id"] = .string("rt-gone")
        let refused = await #expect(throws: GatewayRPCError.self) { try await socket.request("command.dispatch", stray) }
        #expect(refused?.isSessionNotFound == true)
        let missing = await #expect(throws: GatewayRPCError.self) {
            try await socket.request("command.dispatch", ["name": .string("no-such-command")])
        }
        #expect(missing?.code == 4001 && missing?.refusalReason == "unsupported_command")
    }
}

/// Read-only checks against a real local `hermes serve` (`HERMES_REAL_BACKEND=http://127.0.0.1:9119`).
/// Never submits prompts, so it costs nothing.
@Suite("Real backend (read-only)", .enabled(if: ProcessInfo.processInfo.environment["HERMES_REAL_BACKEND"] != nil))
struct RealBackendReadOnlyTests {
    @Test func rosterDecodes() async throws {
        let client = BackendClient(
            baseURL: URL(string: ProcessInfo.processInfo.environment["HERMES_REAL_BACKEND"]!)!,
            credential: nil,
            localTokenProvider: nil
        )
        let status = try await client.status()
        print("[real] version \(status.version ?? "?") auth_required \(status.authRequired)")
        _ = try await client.discoverSessionToken()
        let socket = GatewaySocket(url: try await client.gatewaySocketURL())
        try await socket.connect()
        defer { Task { await socket.close() } }
        let result = try await socket.request("profiles.list", [:])
        guard case .array(let rows)? = result["profiles"] else {
            Issue.record("no profiles in \(result)")
            return
        }
        for bot in rows.map(BotProfile.init(json:)) {
            print("[real] bot \(bot.name) title=\(bot.title) handle=@\(bot.handle) botChat=\(bot.canonicalSession != nil) last=\(bot.lastActive.map { "\($0)" } ?? "-") rev=\(bot.metaRevision.map(String.init) ?? "-") avatar=\(bot.hasAvatar)")
            let list = try await socket.request("session.list", ["profile": .string(bot.name), "title": .string(botChatTitle), "include_hidden": .bool(true), "limit": .number(200)])
            print("[real]   session.list Bot Chat -> \(list["sessions"].map { if case .array(let a) = $0 { a.count } else { -1 } } ?? -1) rows")
            let cron = try await socket.request("cron.manage", ["action": .string("list"), "profile": .string(bot.name), "include_disabled": .bool(true)])
            let jobs: [JSONValue] = if case .array(let jobs)? = cron["jobs"] { jobs } else { [] }
            print("[real]   routines: \(jobs.compactMap(BotRoutine.init(json:)).map { "\($0.title) [\($0.schedule)] bot=\($0.taggedBot ?? "-")" })")
        }
        #expect(!rows.isEmpty)
    }
}

/// Bot Mode's password sign-in (`docs/connecting-and-voice.md` §1) against `backend.py --password`,
/// given as `HERMES_MOCK_BACKEND_PASSWORD`. With `--webapp-gateway`, given as
/// `HERMES_MOCK_BACKEND_WEBAPP`, it signs in as the gateway's Webapp: suffixed cookies and a binding.
@Suite("Mock backend sign-in", .enabled(if: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND"] != nil
    && ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_PASSWORD"] != nil))
struct BackendSignInIntegrationTests {
    private let environment = ProcessInfo.processInfo.environment
    private var baseURL: URL { URL(string: environment["HERMES_MOCK_BACKEND"]!)! }
    private var password: String { environment["HERMES_MOCK_BACKEND_PASSWORD"]! }

    private var expectedNames: Set<String> {
        guard let gateway = environment["HERMES_MOCK_BACKEND_WEBAPP"] else { return ["hermes_session_at", "hermes_session_rt"] }
        let names = ["hermes_session_at", "hermes_session_rt", "hermes_session_provider", "hermes_webapp_signin"]
        return Set(names.map { "\($0)_\(gateway)" })
    }

    private func savedCookies(_ client: BackendClient) async -> [String: String] {
        guard case .cookies(let cookies)? = await client.credential else {
            Issue.record("no cookies saved")
            return [:]
        }
        return cookies
    }

    @Test func signingInStartsASessionAndSigningInAgainReplacesIt() async throws {
        // Cookies from an earlier sign-in, another prefix and names from before the Webapp.
        let earlier = ["hermes_session_at": "earlier", "hermes_session_rt": "earlier", "__Host-hermes_session_at": "earlier"]
        let client = BackendClient(baseURL: baseURL, credential: .cookies(earlier), localTokenProvider: nil)
        try await client.signIn(username: "admin", password: password)
        let first = await savedCookies(client)
        #expect(Set(first.keys) == expectedNames)

        // Signed in: the socket's ticket is minted with the cookies and the socket opens with it.
        let socket = GatewaySocket(url: try await client.gatewaySocketURL())
        try await socket.connect()
        defer { Task { await socket.close() } }
        #expect(!(try await socket.request("profiles.list")["profiles"].items.isEmpty))

        try await client.signIn(username: "admin", password: password)
        let second = await savedCookies(client)
        #expect(Set(second.keys) == expectedNames)
        let access = try #require(first.keys.first { $0.hasPrefix("hermes_session_at") })
        #expect(second[access] != first[access])
        _ = try await client.gatewaySocketURL()
    }

    @Test func aWrongPasswordIsRefused() async throws {
        let client = BackendClient(baseURL: baseURL, credential: nil, localTokenProvider: nil)
        await #expect(throws: BackendClient.Failure.invalidCredentials) {
            try await client.signIn(username: "admin", password: "not-" + password)
        }
        #expect(await client.credential == nil)
    }
}

/// An Automatic link against a mock whose session token changes under it
/// (`/api/mock/rotate-token`, `docs/setup.md` §4.1). The rotation is the whole mock's, so these run
/// only against a mock of their own, given as `HERMES_MOCK_BACKEND_ROTATION`, and one at a time.
@Suite("Mock backend token rotation", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_ROTATION"] != nil))
struct BackendRotationIntegrationTests {
    private var baseURL: URL { URL(string: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_ROTATION"]!)! }

    private func rotate(_ body: [String: Any]) async throws {
        var request = URLRequest(url: baseURL.appending(path: "api/mock/rotate-token"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
    }

    /// A client signed in with the page's token as it stands now.
    private func signedIn(rereads: Bool) async throws -> BackendClient {
        let reader = BackendClient(baseURL: baseURL, credential: nil, localTokenProvider: nil)
        let token = try await reader.discoverSessionToken()
        return BackendClient(baseURL: baseURL, credential: .sessionToken(token), rereadsSessionToken: rereads, localTokenProvider: nil)
    }

    @Test func aRestartedBackendsNewTokenIsReadAgain() async throws {
        let client = try await signedIn(rereads: true)
        let before = await client.credential
        try await rotate([:])

        _ = try await client.recentSessions(profile: nil)
        #expect(await client.isRefused == false)
        #expect(await client.credential != before)
    }

    @Test func aPassingRefusalWithTheSameTokenGetsThrough() async throws {
        let client = try await signedIn(rereads: true)
        let before = await client.credential
        try await rotate(["blips": 1])

        _ = try await client.recentSessions(profile: nil)
        #expect(await client.isRefused == false)
        #expect(await client.credential == before)
    }

    @Test func aRealRefusalStopsAfterOneRetry() async throws {
        let client = try await signedIn(rereads: true)
        try await rotate(["refuse": true])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        try await rotate(["refuse": false])
    }

    @Test func aSocketOpensWithTheRestartedBackendsNewToken() async throws {
        let client = try await signedIn(rereads: true)
        let before = await client.credential
        try await rotate([:])

        let socket = try await client.connectGatewaySocket()
        await socket.close()
        #expect(await client.isRefused == false)
        #expect(await client.credential != before)
    }

    /// A refused socket stops sockets and requests alike, and Check Again opens one once the
    /// backend takes the token again.
    @Test func aRefusedSocketStopsUntilCheckAgain() async throws {
        let client = try await signedIn(rereads: true)
        try await rotate(["refuse": true])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(await client.isRefused)
        try await rotate(["refuse": false])
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }

        await client.allowRequests()
        let socket = try await client.connectGatewaySocket()
        await socket.close()
        #expect(await client.isRefused == false)
    }

    /// A pasted token isn't the page's to change: a new one on the backend is a refusal.
    @Test func aPastedTokenIsNotReadAgain() async throws {
        let client = try await signedIn(rereads: false)
        let before = await client.credential
        try await rotate([:])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        #expect(await client.credential == before)
    }
}

/// A gateway's Webapp, as Hermes 0.23 serves it: the mock started with `--withhold-token page` (a
/// start page without the token) or `--withhold-token unbuilt` (a 404 while the page isn't built),
/// given as `HERMES_MOCK_BACKEND_WITHHELD`, with its `--token` as `HERMES_MOCK_BACKEND_TOKEN`.
@Suite("Mock backend with a withheld token",
       .enabled(if: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_WITHHELD"] != nil))
struct BackendWithheldTokenIntegrationTests {
    private var baseURL: URL { URL(string: ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_WITHHELD"]!)! }

    @Test func signingInByItselfFindsNoTokenAndBotModeStops() async throws {
        let client = BackendClient(baseURL: baseURL, credential: nil, localTokenProvider: nil)
        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            try await client.discoverSessionToken()
        }
        let check = try await client.check()
        #expect(BotModeStop.after(check, signInRefused: false, tokenNotFound: true) == .tokenWithheld)
    }

    @Test func thePastedTokenStillSignsIn() async throws {
        let token = try #require(ProcessInfo.processInfo.environment["HERMES_MOCK_BACKEND_TOKEN"])
        let client = BackendClient(baseURL: baseURL, credential: .sessionToken(token), localTokenProvider: nil)
        let socket = GatewaySocket(url: try await client.gatewaySocketURL())
        try await socket.connect()
        defer { Task { await socket.close() } }
        #expect(!(try await socket.request("profiles.list")["profiles"].items.isEmpty))
    }
}
