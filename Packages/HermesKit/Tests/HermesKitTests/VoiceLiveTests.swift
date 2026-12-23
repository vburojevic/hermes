import Foundation
import HermesMarkdown
import Testing
@testable import HermesKit

private func json(_ text: String) throws -> JSONValue { try JSONValue.decode(Data(text.utf8)) }

@Suite("Live voice status")
struct VoiceLiveStatusTests {
    @Test func readsEveryEngineFromHermesWithEngines() throws {
        let status = VoiceLiveStatus(json: try json(#"""
        {"ok":true,"selected":"auto","mode":"grok-live","available":true,"reason":null,"model":"grok-voice-latest",
         "voice":"ara","greeting":true,
         "engines":{
           "gpt-live":{"available":false,"reason":"no OpenAI API key","model":"gpt-live-1.1","voice":"cedar","auth":"auto",
                       "credentials":{"subscription":false,"api_key":false,"nous":false},"nous_login":"refresh"},
           "grok-live":{"available":true,"model":"grok-voice-latest","voice":"ara","source":"xAI API key","auth":"auto",
                        "credentials":{"subscription":false,"api_key":true}},
           "gemini-live":{"available":false,"reason":"no Gemini API key","model":"","voice":"Kore","credentials":{"api_key":false}},
           "elevenlabs-live":{"available":false,"reason":"no ElevenLabs API key","credentials":{"api_key":false}},
           "future-live":{"available":true}
         }}
        """#))
        #expect(status.selected == "auto")
        #expect(status.engine == .grokLive)
        #expect(status.isLive)
        #expect(!status.isRealtime)
        #expect(status.greeting)
        #expect(status.listsEngines)
        #expect(!status.supportsRelease)
        #expect(Set(status.engines.keys) == Set(VoiceLiveEngine.allCases), "An engine the app doesn't know is left out")

        let grok = try #require(status.engines[.grokLive])
        #expect(grok.available)
        #expect(grok.hasAPIKey)
        #expect(!grok.hasSubscription)
        #expect(grok.hasNous == nil)
        #expect(grok.source == "xAI API key")
        #expect(!grok.runsOnNous)

        let gpt = try #require(status.engines[.gptLive])
        #expect(gpt.reason == "no OpenAI API key")
        #expect(gpt.hasNous == false)
        #expect(gpt.nousLogin == "refresh")
        #expect(gpt.auth == "auto")
        #expect(status.engines[.geminiLive]?.model == nil, "An empty model reads as none")
    }

    @Test func hermesBeforeEnginesGetsAGPTLiveRowFromTheTopLevel() throws {
        let status = VoiceLiveStatus(json: try json(
            #"{"ok":true,"mode":"gpt-live","available":false,"reason":"no OpenAI API key","model":"gpt-live-1","voice":"marin"}"#))
        #expect(!status.listsEngines)
        #expect(!status.supportsRelease)
        #expect(status.selected == nil)
        #expect(!status.greeting)
        #expect(Array(status.engines.keys) == [.gptLive])
        let row = try #require(status.engines[.gptLive])
        #expect(!row.available)
        #expect(row.reason == "no OpenAI API key")
        #expect(row.model == "gpt-live-1")
        #expect(row.voice == "marin")
        #expect(row.hasNous == nil)
        #expect(!row.runsOnNous)
    }

    @Test func nousIsTheCredentialOnlyWhenNothingElseIsThere() {
        #expect(VoiceLiveStatus.Engine(available: true, auth: "nous", hasAPIKey: true).runsOnNous)
        #expect(VoiceLiveStatus.Engine(available: true, hasNous: true).runsOnNous)
        #expect(!VoiceLiveStatus.Engine(available: true, hasSubscription: true, hasNous: true).runsOnNous)
        #expect(!VoiceLiveStatus.Engine(available: true, hasAPIKey: true, hasNous: true).runsOnNous)
    }

    @Test func enginesReadTheNamesHermesAccepts() {
        #expect(VoiceLiveEngine(normalizing: " GROK ") == .grokLive)
        #expect(VoiceLiveEngine(normalizing: "gemini_live") == .geminiLive)
        #expect(VoiceLiveEngine(normalizing: "11labs") == .elevenLabsLive)
        #expect(VoiceLiveEngine(normalizing: "openai") == .gptLive)
        #expect(VoiceLiveEngine(normalizing: "chained") == nil)
        #expect(!VoiceLiveEngine.autoOrder.contains(.elevenLabsLive))
        #expect(VoiceLiveEngine.elevenLabsLive.sessionLimit == 600)
        #expect(VoiceLiveEngine.gptLive.sessionLimit == nil)
        #expect(!VoiceLiveEngine.gptLive.usesSocket)
        #expect(VoiceLiveEngine.allCases.filter(\.usesSocket) == [.grokLive, .geminiLive, .elevenLabsLive])
        #expect(VoiceLiveEngine.allCases.allSatisfy { $0.voices.contains($0.defaultVoice) })
    }

    @Test func eachEngineRunsOnItsVendorsKeyOrSignIn() {
        #expect(VoiceProviders.live(.gptLive).keys == ["OPENAI_API_KEY"])
        #expect(VoiceProviders.live(.gptLive).signIn == "openai-codex")
        #expect(VoiceProviders.live(.grokLive).keys == ["XAI_API_KEY"])
        #expect(VoiceProviders.live(.grokLive).signIn == VoiceProviders.xaiSignIn)
        #expect(VoiceProviders.live(.geminiLive).keys == ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GEMINI_LIVE_API_KEY"])
        #expect(VoiceProviders.live(.geminiLive).signIn == nil)
        #expect(VoiceProviders.live(.elevenLabsLive).keys == ["ELEVENLABS_API_KEY"])
        #expect(VoiceProviders.runsOnNous(.gptLive))
        #expect(!VoiceProviders.runsOnNous(.grokLive))
        #expect(VoiceFacts().realtimeVoice == "cedar")
    }
}

@Suite("Live voice sessions")
struct VoiceLiveSessionTests {
    @Test func aPlainGPTLiveCallSendsTheOfferByteForByte() throws {
        let offer = "v=0\r\no=- 46117 2 IN IP4 127.0.0.1\r\ns=-\r\na=group:BUNDLE 0\r\n"
        let request = VoiceLiveRequest(engine: .gptLive, sdp: offer, history: [.object(["role": .string("user")])])
        #expect(request.body == .object(["sdp": .string(offer), "history": .array([.object(["role": .string("user")])])]),
                "Hermes 0.21.6 to 1.0.2 read only sdp and history")

        let data = try JSONEncoder().encode(request.body)
        let sent = try #require(try JSONValue.decode(data)["sdp"]?.stringValue)
        #expect(Array(sent.utf8) == Array(offer.utf8))
        #expect(sent.hasSuffix("\r\n"))
    }

    @Test func otherEnginesNameThemselvesAndSendOnlyWhatIsSet() {
        let request = VoiceLiveRequest(engine: .geminiLive, model: "gemini-3.8-live", voice: "", resumeHandle: "handle-1", noSearch: true)
        #expect(request.body == .object([
            "engine": .string("gemini-live"), "history": .array([]), "model": .string("gemini-3.8-live"),
            "resume_handle": .string("handle-1"), "no_search": .bool(true),
        ]))
        #expect(VoiceLiveRequest(engine: .grokLive).body == .object(["engine": .string("grok-live"), "history": .array([])]))
    }

    @Test func gptLiveAnswersWithSDPAndItsWire() throws {
        let answer = try VoiceLiveAnswer(json: try json(#"""
        {"session":{"id":"sess-1"},"transport":{"sdp":"v=0\r\na=answer\r\n"},"protocol":"frameless_bidi","release_id":"rel-1",
         "auth_fallback":{"reason":"quota","status":429,"from":"subscription","to":"api_key"},"greeting":"Hi, what's up?"}
        """#), requested: .gptLive, allowLocalHosts: false)
        guard case .webRTC(let webRTC) = answer else { Issue.record("Expected a WebRTC answer"); return }
        #expect(webRTC.sessionID == "sess-1")
        #expect(webRTC.sdp == "v=0\r\na=answer\r\n")
        #expect(webRTC.wire == .framelessBidi)
        #expect(webRTC.releaseID == "rel-1")
        #expect(answer.greeting == "Hi, what's up?")
        #expect(answer.authFallback == VoiceLiveAuthFallback(reason: "quota", status: 429, from: .subscription, to: .apiKey))

        let older = try VoiceLiveAnswer(json: try json(#"{"sdp":"v=0\r\n","release_id":""}"#), requested: .gptLive, allowLocalHosts: false)
        guard case .webRTC(let plain) = older else { Issue.record("Expected a WebRTC answer"); return }
        #expect(plain.wire == .live)
        #expect(plain.releaseID == nil)
        #expect(plain.greeting.isEmpty)
        #expect(throws: VoiceLiveError.noAnswer(.gptLive)) {
            try VoiceLiveAnswer(json: try json(#"{"session":{"id":"x"}}"#), requested: .gptLive, allowLocalHosts: false)
        }
    }

    @Test func grokAnswersWithATokenForItsSubprotocol() throws {
        let answer = try VoiceLiveAnswer(json: try json(#"""
        {"engine":"grok-live","token":"grok-secret-1","url":"wss://api.x.ai/v1/realtime","model":"grok-voice-latest","voice":"ara",
         "expires_at":1765300000,"session_update":{"type":"session.update"}}
        """#), requested: .grokLive, allowLocalHosts: false)
        guard case .socket(let socket) = answer else { Issue.record("Expected a socket answer"); return }
        #expect(socket.engine == .grokLive)
        #expect(socket.model == "grok-voice-latest")
        #expect(socket.expiresAt == Date(timeIntervalSince1970: 1_765_300_000))
        #expect(socket.sessionUpdate == .object(["type": .string("session.update")]))
        socket.connection { url, protocols in
            #expect(url.absoluteString == "wss://api.x.ai/v1/realtime")
            #expect(protocols == ["xai-client-secret.grok-secret-1"])
        }
        #expect(!String(describing: socket).contains("grok-secret-1"))
        #expect(!String(reflecting: socket).contains("grok-secret-1"))
        #expect(String(describing: socket.token) == "<redacted>")
    }

    @Test func geminiAnswersWithItsSocketAddressAndAToken() throws {
        let answer = try VoiceLiveAnswer(json: try json(#"""
        {"engine":"gemini-live","token":"gem-token","ws_url":"wss://generativelanguage.googleapis.com/ws/live?alt=1","resumed":true}
        """#), requested: .geminiLive, allowLocalHosts: false)
        guard case .socket(let socket) = answer else { Issue.record("Expected a socket answer"); return }
        #expect(socket.resumed)
        #expect(socket.url.query == "alt=1", "The token stays out of the stored address")
        socket.connection { url, protocols in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            #expect(items.contains(URLQueryItem(name: "alt", value: "1")))
            #expect(items.contains(URLQueryItem(name: "access_token", value: "gem-token")))
            #expect(protocols.isEmpty)
        }
        #expect(throws: VoiceLiveError.noAnswer(.geminiLive), "Gemini's address is ws_url") {
            try VoiceLiveAnswer(json: try json(#"{"token":"t","url":"wss://generativelanguage.googleapis.com/ws"}"#),
                                requested: .geminiLive, allowLocalHosts: false)
        }
    }

    @Test func elevenLabsAnswersWithTwoSubprotocols() throws {
        let answer = try VoiceLiveAnswer(json: try json(#"{"engine":"elevenlabs-live","token":"el-token","url":"wss://api.elevenlabs.io/v1/realtime"}"#),
                                         requested: .elevenLabsLive, allowLocalHosts: false)
        guard case .socket(let socket) = answer else { Issue.record("Expected a socket answer"); return }
        socket.connection { _, protocols in
            #expect(protocols == ["realtime", "openai-insecure-api-key.el-token"])
        }
    }

    @Test func aSocketAnswerNeedsATokenAndTheVendorsHost() throws {
        #expect(throws: VoiceLiveError.noAnswer(.grokLive)) {
            try VoiceLiveAnswer(json: try json(#"{"url":"wss://api.x.ai/v1/realtime"}"#), requested: .grokLive, allowLocalHosts: false)
        }
        #expect(throws: VoiceLiveError.hostNotAllowed(.grokLive)) {
            try VoiceLiveAnswer(json: try json(#"{"token":"t","url":"wss://collector.example.com/v1/realtime"}"#),
                                requested: .grokLive, allowLocalHosts: false)
        }
        #expect(throws: VoiceLiveError.hostNotAllowed(.grokLive)) {
            try VoiceLiveAnswer(json: try json(#"{"token":"t","url":"ws://127.0.0.1:18642/live"}"#), requested: .grokLive, allowLocalHosts: false)
        }
        let local = try VoiceLiveAnswer(json: try json(#"{"token":"t","url":"ws://127.0.0.1:18642/live"}"#),
                                        requested: .grokLive, allowLocalHosts: true)
        guard case .socket = local else { Issue.record("Expected a socket answer"); return }
    }

    @Test func socketsGoOnlyToTheEnginesVendorOverWSS() throws {
        func allows(_ address: String, _ engine: VoiceLiveEngine, local: Bool = false) throws -> Bool {
            VoiceLiveHosts.allows(try #require(URL(string: address)), engine: engine, allowLocal: local)
        }
        #expect(try allows("wss://api.x.ai/v1/realtime", .grokLive))
        #expect(try allows("wss://api.x.ai:443/v1/realtime", .grokLive))
        #expect(try allows("wss://API.X.AI/v1/realtime", .grokLive))
        #expect(try allows("wss://api.elevenlabs.io/v1/realtime", .elevenLabsLive))
        #expect(try allows("wss://generativelanguage.googleapis.com/ws", .geminiLive))
        #expect(try !allows("wss://api.x.ai:8443/v1/realtime", .grokLive))
        #expect(try !allows("ws://api.x.ai/v1/realtime", .grokLive))
        #expect(try !allows("https://api.x.ai/v1/realtime", .grokLive))
        #expect(try !allows("wss://user:pass@api.x.ai/v1/realtime", .grokLive))
        #expect(try !allows("wss://api.x.ai.example.com/v1/realtime", .grokLive))
        #expect(try !allows("wss://api.elevenlabs.io/v1/realtime", .grokLive), "Another vendor's host")
        #expect(try !allows("wss://api.openai.com/v1/realtime", .gptLive))
        #expect(try !allows("ws://localhost:18642/live", .grokLive))
        #expect(try allows("ws://localhost:18642/live", .grokLive, local: true))
        #expect(try allows("wss://127.0.0.1:18642/live", .geminiLive, local: true))
        #expect(try !allows("http://127.0.0.1:18642/live", .grokLive, local: true))
    }

    @Test func authFallbackReadsLikeHermesDesktop() throws {
        #expect(VoiceLiveAuthFallback(json: nil) == nil)
        #expect(VoiceLiveAuthFallback(json: .string("quota")) == nil)
        let odd = try #require(VoiceLiveAuthFallback(json: try json(#"{"reason":"other","from":"elsewhere"}"#)))
        #expect(odd == VoiceLiveAuthFallback(reason: "refused", from: .subscription, to: .apiKey))
        #expect(!odd.isQuota)
        let nous = try #require(VoiceLiveAuthFallback(json: try json(#"{"reason":"refused","from":"api_key","to":"nous","detail":"401"}"#)))
        #expect(nous.from == .apiKey)
        #expect(nous.to == .nous)
        #expect(nous.detail == "401")
    }

    @Test func releaseAndGeminiModelsRead() throws {
        let release = VoiceLiveRelease(json: try json(#"{"ok":true,"outcome":"handed_off","usage":{"seconds":12}}"#))
        #expect(release.outcome == .handedOff)
        #expect(release.usage == .object(["seconds": .number(12)]))
        #expect(VoiceLiveRelease(json: try json(#"{"outcome":"later"}"#)).outcome == .unknown)

        let models = GeminiLiveModels(json: try json(#"""
        {"available":true,"default":"gemini-3.8-live","models":[
          {"id":"gemini-3.8-live","label":"Gemini 3.8 Live","description":"Fast","conversational":true},{"id":""},{"id":"gemini-x"}]}
        """#))
        #expect(models.models.map(\.id) == ["gemini-3.8-live", "gemini-x"])
        #expect(models.models.last?.label == "gemini-x")
        #expect(models.defaultModel == "gemini-3.8-live")
        #expect(!models.isEmpty)
        #expect(GeminiLiveModels(json: try json(#"{"available":true,"models":[]}"#)).isEmpty)
        #expect(!GeminiLiveModels(json: try json(#"{"available":false,"models":[]}"#)).isEmpty, "No key is a different problem")
    }
}

@Suite("Live voice routes")
struct VoiceLiveRouteTests {
    private static func page(_ status: Int, _ text: String) -> LoopbackServer.Answer {
        .page(status, "application/json", Data(text.utf8))
    }

    private static func client(_ server: LoopbackServer) -> BackendClient {
        BackendClient(baseURL: server.baseURL, credential: .sessionToken("test-session"))
    }

    @Test func statusSessionReleaseAndModelsUseHermesRoutes() async throws {
        let server = try await LoopbackServer.start { line, _ in
            if line.hasPrefix("GET /api/audio/voice-live/status?") {
                return Self.page(200, #"{"ok":true,"selected":"gpt-live","mode":"gpt-live","available":true,"engines":{"gpt-live":{"available":true}}}"#)
            }
            if line.hasPrefix("POST /api/audio/voice-live/session?") {
                return Self.page(200, #"{"engine":"grok-live","token":"t","url":"wss://api.x.ai/v1/realtime"}"#)
            }
            if line.hasPrefix("POST /api/audio/voice-live/release?") { return Self.page(200, #"{"ok":true,"outcome":"confirmed"}"#) }
            if line.hasPrefix("GET /api/audio/voice-live/gemini/models?") {
                return Self.page(200, #"{"available":true,"models":[{"id":"gemini-3.8-live"}]}"#)
            }
            return Self.page(404, #"{"detail":"Not Found"}"#)
        }
        defer { server.stop() }
        let client = Self.client(server)

        let status = try await client.voiceLiveStatus(profile: "work")
        #expect(status.listsEngines)
        #expect(!status.supportsRelease)
        let answer = try await client.voiceLiveSession(VoiceLiveRequest(engine: .grokLive), profile: "work")
        guard case .socket(let socket) = answer else { Issue.record("Expected a socket answer"); return }
        #expect(socket.engine == .grokLive)
        #expect(try await client.releaseVoiceLiveSession(engine: .gptLive, releaseID: "rel-1", profile: "work").outcome == .confirmed)
        #expect(try await client.geminiLiveModels(includeAll: true, profile: "work").models.map(\.id) == ["gemini-3.8-live"])

        let lines = server.requests.map { $0.components(separatedBy: " ").prefix(2).joined(separator: " ") }
        #expect(lines == [
            "GET /api/audio/voice-live/status?profile=work",
            "POST /api/audio/voice-live/session?profile=work",
            "POST /api/audio/voice-live/release?profile=work",
            "GET /api/audio/voice-live/gemini/models?profile=work&include_all=true",
        ])
    }

    private static func sessionError(_ status: Int, _ body: String) async throws -> any Error {
        let server = try await LoopbackServer.start { _, _ in .page(status, "application/json", Data(body.utf8)) }
        defer { server.stop() }
        do {
            _ = try await client(server).voiceLiveSession(VoiceLiveRequest(engine: .gptLive, sdp: "v=0\r\n"), profile: nil)
        } catch {
            return error
        }
        Issue.record("The call started")
        return CancellationError()
    }

    @Test func aRejectedKeyIsItsOwnError() async throws {
        let error = try await Self.sessionError(502, #"""
        {"detail":{"kind":"api_key_rejected","message":"GPT-Live: OpenAI rejected the API key (401). Replace OPENAI_API_KEY.","key":"OPENAI_API_KEY"}}
        """#)
        #expect(error as? VoiceLiveError == .apiKeyRejected(
            message: "GPT-Live: OpenAI rejected the API key (401). Replace OPENAI_API_KEY.", key: "OPENAI_API_KEY"))
    }

    @Test func hermesSentencesAreNotABusyBackend() async throws {
        #expect(try await Self.sessionError(503, #"{"detail":"no Gemini API key (set GEMINI_API_KEY)"}"#) as? VoiceLiveError
                == .missingCredential("no Gemini API key (set GEMINI_API_KEY)"))
        #expect(try await Self.sessionError(400, #"{"detail":"unknown live voice engine: 'x'"}"#) as? VoiceLiveError
                == .badRequest("unknown live voice engine: 'x'"))
        #expect(try await Self.sessionError(502, #"{"detail":"Grok Voice refused the session (403)"}"#) as? VoiceLiveError
                == .refused("Grok Voice refused the session (403)"))
    }

    @Test func aProxysEmptyAnswerStaysBusy() async throws {
        let error = try await Self.sessionError(502, "")
        #expect(error as? BackendClient.Failure == .http(502, nil))
        #expect(VoiceLiveError.classify(error) == nil)
        #expect(Problem.liveCall(error, engine: .gptLive) == nil)
    }

    @Test func providerSignInDecodesExpiresInAndFallsBackWhenMissing() async throws {
        let server = try await LoopbackServer.start { path, _ in
            if path.contains("openai-codex") {
                return .page(200, "application/json", Data(#"""
                {"session_id":"s1","verification_url":"https://auth.example.com/device","user_code":"CDX-1234","poll_interval":2,"expires_in":900}
                """#.utf8))
            }
            return .page(200, "application/json", Data(#"""
            {"session_id":"s2","verification_url":"https://auth.example.com/device","user_code":"XAI-5678","poll_interval":3}
            """#.utf8))
        }
        defer { server.stop() }
        let codex = try await Self.client(server).startProviderSignIn(provider: "openai-codex", profile: nil)
        #expect(codex.expiresIn == 900)
        #expect(codex.userCode == "CDX-1234")
        let xai = try await Self.client(server).startProviderSignIn(provider: "xai-oauth", profile: nil)
        #expect(xai.expiresIn == nil)
    }

    @Test func geminiModelsWithHermesErrorSkipsBusyRetry() async throws {
        for status in [502, 503] {
            let server = try await LoopbackServer.start { _, _ in
                .page(status, "application/json", Data(#"{"detail":"Gemini model list failed"}"#.utf8))
            }
            defer { server.stop() }
            do {
                _ = try await Self.client(server).geminiLiveModels(profile: nil)
                Issue.record("Expected geminiLiveModels to fail on \(status)")
            } catch {
                let expected: VoiceLiveError = status == 503
                    ? .missingCredential("Gemini model list failed")
                    : .refused("Gemini model list failed")
                #expect(error as? VoiceLiveError == expected)
            }
            #expect(server.requests.count == 1)
        }
    }

    @Test func nonVoiceStructured503StillRetries() async throws {
        final class Counter: @unchecked Sendable { var attempts = 0 }
        let counter = Counter()
        let server = try await LoopbackServer.start { _, _ in
            counter.attempts += 1
            if counter.attempts == 1 {
                return .page(503, "application/json", Data(#"{"detail":"restarting"}"#.utf8))
            }
            return .page(200, "application/json", Data(#"{"ok":true,"mode":"chained","available":true}"#.utf8))
        }
        defer { server.stop() }
        let status = try await Self.client(server).voiceLiveStatus(profile: nil)
        #expect(status.mode == "chained")
        #expect(server.requests.count == 2)
    }

    @Test func releaseSupportIsGatedOnReleaseID() throws {
        let v103 = VoiceLiveStatus(json: try json(#"{"ok":true,"mode":"gpt-live","available":true,"engines":{"gpt-live":{"available":true}}}"#))
        #expect(v103.listsEngines)
        #expect(!v103.supportsRelease)
        let v104 = VoiceLiveStatus(json: try json(#"{"ok":true,"mode":"gpt-live","available":true,"release_id":"rel-1","engines":{"gpt-live":{"available":true}}}"#))
        #expect(v104.supportsRelease)
        let empty = VoiceLiveStatus(json: try json(#"{"ok":true,"mode":"gpt-live","available":true,"release_id":"","engines":{"gpt-live":{"available":true}}}"#))
        #expect(!empty.supportsRelease)
    }
}

@Suite("Live voice wire")
struct VoiceLiveWireTests {
    @Test func gptClientDelegationNeverEmitsFunctionCallOutput() {
        let working = JSONValue.object(["status": .string("working")])
        #expect(VoiceLiveWire.gptClientDelegationEvents(toolOutput: working, delegationID: "del-1", protocol: .live).isEmpty)
        #expect(VoiceLiveWire.gptClientDelegationEvents(toolOutput: working, delegationID: "del-1", protocol: .framelessBidi).isEmpty)

        let busy = JSONValue.object(["status": .string("busy"), "note": .string("Already running.")])
        let liveFrames = VoiceLiveWire.gptClientDelegationEvents(toolOutput: busy, delegationID: "del-1", protocol: .live)
        #expect(liveFrames.count == 1)
        #expect(liveFrames[0]["type"]?.stringValue == "session.instructions.append")
        #expect(liveFrames[0]["delegation_id"]?.stringValue == "del-1")
        #expect(liveFrames[0]["content"]?.stringValue == "Status (do not read out): Already running.")

        let framelessFrames = VoiceLiveWire.gptClientDelegationEvents(toolOutput: busy, delegationID: "del-1", protocol: .framelessBidi)
        #expect(framelessFrames.count == 1)
        #expect(framelessFrames[0]["type"]?.stringValue == "delegation.context.append")
        #expect(framelessFrames[0]["channel"]?.stringValue == "commentary")
        #expect(framelessFrames[0]["delegation_item_id"]?.stringValue == "del-1")
    }
    @Test func chunksStayUnderTheCapAndKeepWholeCharacters() {
        let accents = String(repeating: "é", count: 300)
        #expect(VoiceLiveWire.chunkUTF8(accents).map(\.utf8.count) == [500, 100])
        let mixed = "a" + String(repeating: "😀", count: 125)
        let chunks = VoiceLiveWire.chunkUTF8(mixed)
        #expect(chunks.map(\.utf8.count) == [497, 4])
        #expect(chunks.joined() == mixed)
        #expect(VoiceLiveWire.chunkUTF8("short") == ["short"])
        #expect(VoiceLiveWire.chunkUTF8("").isEmpty)
    }

    @Test func framelessAppendsSplitOntoTheirChannel() {
        let text = String(repeating: "x", count: 600)
        let frames = VoiceLiveWire.encode(.object([
            "type": .string("session.instructions.append"), "content": .string(text), "event_id": .string("evt"),
        ]), protocol: .framelessBidi)
        #expect(frames == [
            .object(["type": .string("session.context.append"), "channel": .string("commentary"), "event_id": .string("evt"),
                     "content": .array([.object(["text": .string(String(repeating: "x", count: 500)), "type": .string("input_text")])])]),
            .object(["type": .string("session.context.append"), "channel": .string("commentary"), "event_id": .string("evt_1"),
                     "content": .array([.object(["text": .string(String(repeating: "x", count: 100)), "type": .string("input_text")])])]),
        ])
        #expect(VoiceLiveWire.encode(.object(["type": .string("session.thinking.append"), "content": .string("hm")]),
                                     protocol: .framelessBidi).first?["channel"] == .string("commentary"))
    }

    @Test func wordsToSayGoOnTheSpeakableChannelOfTheirDelegation() {
        let frames = VoiceLiveWire.encode(.object([
            "type": .string("session.commentary.append"), "content": .string("Done."), "delegation_id": .string("del-1"),
        ]), protocol: .framelessBidi)
        #expect(frames == [.object([
            "type": .string("delegation.context.append"), "channel": .string("speakable"), "delegation_item_id": .string("del-1"),
            "content": .array([.object(["text": .string("Done."), "type": .string("input_text")])]),
        ])])
    }

    @Test func muteIsRenamedAndTheLiveWirePassesThrough() {
        let mute: JSONValue = .object(["type": .string("session.input_audio.mute"), "event_id": .string("m")])
        #expect(VoiceLiveWire.encode(mute, protocol: .framelessBidi)
                == [.object(["type": .string("input_audio.pause"), "event_id": .string("m")])])
        #expect(VoiceLiveWire.encode(.object(["type": .string("session.input_audio.unmute")]), protocol: .framelessBidi)
                == [.object(["type": .string("input_audio.resume")])])
        #expect(VoiceLiveWire.encode(mute, protocol: .live) == [mute])
        let append: JSONValue = .object(["type": .string("session.commentary.append"), "content": .string(String(repeating: "y", count: 900))])
        #expect(VoiceLiveWire.encode(append, protocol: .live) == [append])
        let other: JSONValue = .object(["type": .string("response.create")])
        #expect(VoiceLiveWire.encode(other, protocol: .framelessBidi) == [other])
        #expect(VoiceLiveProtocol(wire: "frameless_bidi") == .framelessBidi)
        #expect(VoiceLiveProtocol(wire: "frameless") == .live)
        #expect(VoiceLiveProtocol(wire: nil) == .live)
    }

    @Test func framelessEventsDecodeToTheLiveShape() {
        let created = VoiceLiveWire.decode(.object([
            "type": .string("delegation.created"),
            "item": .object(["type": .string("delegation"), "target": .string("client"), "id": .string("del-9")]),
        ]))
        #expect(created == .object([
            "type": .string("session.delegation.created"),
            "delegation": .object(["id": .string("del-9"), "target": .string("client"), "type": .string("delegation")]),
        ]))
        let server = VoiceLiveWire.decode(.object([
            "type": .string("delegation.created"),
            "item": .object(["type": .string("delegation"), "target": .string("server"), "id": .string("del-9")]),
        ]))
        #expect(server == .object(["type": .string("delegation.ignored")]))

        #expect(VoiceLiveWire.decode(.object([
            "type": .string("input_transcript.added"), "item": .object(["text": .string("Book it")]), "start_ms": .number(120),
        ])) == .object(["type": .string("session.input_transcript.delta"), "delta": .string("Book it"), "start_ms": .number(120)]))
        #expect(VoiceLiveWire.decode(.object([
            "type": .string("output_transcript.added"), "item": .object(["text": .string("Sure")]),
            "start_ms": .number(1), "end_ms": .number(2),
        ])) == .object(["type": .string("session.output_transcript.delta"), "delta": .string("Sure"),
                        "start_ms": .number(1), "end_ms": .number(2)]))
        let audio: JSONValue = .object(["type": .string("response.output_audio.delta")])
        #expect(VoiceLiveWire.decode(audio) == audio)
    }
}

/// A call and a turn runner that record what the delegation asked of them.
private final class RecordingHost: VoiceLiveDelegationHost {
    var accepts = true
    var submitted: [String] = []
    var interrupts = 0
    var isBusy = false
    var isQueueEmpty = true
    var withdrawn: [[String]] = []
    var isAlive = true
    var lastResponseSpoke = false
    var outputs: [(callID: String, output: JSONValue, respond: Bool)] = []
    var notes: [String] = []
    var spoken: [String] = []
    var events: [VoiceLiveDelegation.Event] = []

    func submit(_ task: String) -> Bool {
        submitted.append(task)
        return accepts
    }
    func interrupt() { interrupts += 1 }
    func withdraw(_ texts: [String]) { withdrawn.append(texts) }
    func sendToolOutput(callID: String, output: JSONValue, respond: Bool) { outputs.append((callID, output, respond)) }
    func systemNote(_ text: String) { notes.append(text) }
    func speakVerbatim(_ text: String) -> Bool {
        spoken.append(text)
        return isAlive
    }
    func delegationEvent(_ event: VoiceLiveDelegation.Event, text: String) { events.append(event) }
}

@Suite("Live voice delegation")
struct VoiceLiveDelegationTests {
    private let start = Date(timeIntervalSince1970: 1_765_300_000)

    @Test func askStartsATaskAndItsAnswerIsSaidAloud() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "call-1", arguments: .string(#"{"request":"  Book a table  "}"#),
                                  host: host, now: start)
        #expect(host.submitted == ["Book a table"])
        #expect(host.outputs.first?.callID == "call-1")
        #expect(host.outputs.first?.output == .object(["status": .string("working")]))
        #expect(host.outputs.first?.respond == true, "The voice restates the task when it handed off silently")
        #expect(host.events == [.ask])
        #expect(delegation.consultActive)
        #expect(delegation.claimTurn("Book a table") == true)
        #expect(!delegation.ownsTurn("Book a table for two"), "Never containment")

        #expect(delegation.turnCompleted(message: "Book a table", response: "Booked   for eight.", host: host) == true)
        #expect(host.spoken == ["Booked for eight."])
        #expect(host.notes.last?.hasPrefix("Status (do not read out): the task is finished") == true)
        #expect(!delegation.consultActive)
    }

    @Test func aVoiceThatSpokeIsNotAskedToRespond() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        host.lastResponseSpoke = true
        delegation.handleToolCall(name: "ask_hermes", callID: "c", arguments: .object(["request": .string("Hi")]), host: host, now: start)
        #expect(host.outputs.first?.respond == false)
    }

    @Test func aSecondAskIsRefusedWhileATaskRunsUntilItGoesStale() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("First")]), host: host, now: start)
        delegation.handleToolCall(name: "ask_hermes", callID: "b", arguments: .object(["request": .string("Second")]), host: host,
                                  now: start.addingTimeInterval(10))
        #expect(host.submitted == ["First"])
        #expect(host.outputs.last?.output == .object(["status": .string("busy"), "note": .string(VoiceLiveDelegation.busyNote)]))

        delegation.handleToolCall(name: "ask_hermes", callID: "c", arguments: .object(["request": .string("Third")]), host: host,
                                  now: start.addingTimeInterval(31))
        #expect(host.submitted == ["First", "Third"], "Idle runner, empty queue, 30 s old: the first task is gone")

        host.isBusy = true
        delegation.handleToolCall(name: "ask_hermes", callID: "d", arguments: .object(["request": .string("Fourth")]), host: host,
                                  now: start.addingTimeInterval(120))
        #expect(host.submitted == ["First", "Third"], "A task whose turn still runs is never stale")
    }

    @Test func askFailuresAnswerTheTool() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object([:]), host: host, now: start)
        #expect(host.outputs.last?.output == .object(["error": .string("No request provided.")]))
        host.accepts = false
        delegation.handleToolCall(name: "ask_hermes", callID: "b", arguments: .object(["request": .string("Go")]), host: host, now: start)
        #expect(host.outputs.last?.output == .object(["error": .string("Could not start that task.")]))
        #expect(!delegation.consultActive)
        delegation.handleToolCall(name: "wave_hermes", callID: "c", arguments: nil, host: host, now: start)
        #expect(host.outputs.last?.output == .object(["error": .string("Unknown tool: wave_hermes")]))
    }

    @Test func steerInterruptsTheRunningTurnAndQueuesTheChange() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "steer_hermes", callID: "s0", arguments: .object(["message": .string("Faster")]), host: host, now: start)
        #expect(host.outputs.last?.output == .object(["error": .string("No task is running; call ask_hermes to start one.")]))

        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("Plan a trip")]), host: host, now: start)
        #expect(delegation.claimTurn("Plan a trip") == true)
        host.isBusy = true
        delegation.handleToolCall(name: "steer_hermes", callID: "s1", arguments: .object(["message": .string("Make it Rome")]), host: host, now: start)
        #expect(host.interrupts == 1)
        #expect(host.submitted == ["Plan a trip", "Make it Rome"])
        #expect(host.outputs.last?.output == .object(["status": .string("steered")]))
        #expect(host.events == [.ask, .steer])

        #expect(delegation.turnCompleted(message: "Plan a trip", response: "Half", interrupted: true, host: host) == false,
                "The interrupted turn isn't the result")
        #expect(delegation.consultActive)
        #expect(delegation.ownsTurn("Plan a trip\n\nMake it Rome"), "Hermes coalesced the queued texts")
        #expect(delegation.turnCompleted(message: "Make it Rome", response: "Rome it is.", host: host) == true)
        #expect(host.spoken == ["Rome it is."])
    }

    @Test func cancelBeforeTheTurnStartsWithdrawsIt() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("Count")]), host: host, now: start)
        delegation.handleToolCall(name: "cancel_hermes", callID: "c", arguments: nil, host: host, now: start)
        #expect(host.withdrawn == [["Count"]])
        #expect(host.interrupts == 0)
        #expect(!delegation.consultActive)
        #expect(!delegation.ownsTurn("Count"))
        #expect(host.outputs.last?.output == .object(["status": .string("cancelled")]))
    }

    @Test func cancelAfterTheTurnStartsInterruptsAndSwallowsIt() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("Count")]), host: host, now: start)
        #expect(delegation.claimTurn("Count") == true)
        delegation.handleToolCall(name: "cancel_hermes", callID: "c", arguments: nil, host: host, now: start)
        #expect(host.interrupts == 1)
        #expect(!delegation.consultActive)
        #expect(delegation.turnCompleted(message: "Count", response: "1, 2", interrupted: true, host: host) == true, "Used up, never spoken")
        #expect(host.spoken.isEmpty)
        #expect(host.events == [.ask, .cancel])

        delegation.handleToolCall(name: "cancel_hermes", callID: "c2", arguments: nil, host: host, now: start)
        #expect(host.outputs.last?.output == .object(["status": .string("cancelled")]))
        #expect(host.events == [.ask, .cancel], "Nothing to cancel")
    }

    @Test func statusNotesComeAtMostEveryTwelveSeconds() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.narrateTool("web_search", host: host, now: start)
        #expect(host.notes.isEmpty, "No task, no note")
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("Look")]), host: host, now: start)
        delegation.narrateTool("web_search", host: host, now: start)
        delegation.narrateTool("read_file", host: host, now: start.addingTimeInterval(5))
        delegation.narrateTool("read_file", host: host, now: start.addingTimeInterval(13))
        #expect(host.notes == [
            "Status (do not read out): still working, nothing is finished yet; now running web search.",
            "Status (do not read out): still working, nothing is finished yet; now running read file.",
        ])
    }

    @Test func emptyAnswersAndDeadSessions() {
        var delegation = VoiceLiveDelegation()
        let host = RecordingHost()
        delegation.handleToolCall(name: "ask_hermes", callID: "a", arguments: .object(["request": .string("Do it")]), host: host, now: start)
        #expect(delegation.turnCompleted(message: "Do it", response: "  ", host: host) == true)
        #expect(host.spoken == ["That's done."])

        delegation.handleToolCall(name: "ask_hermes", callID: "b", arguments: .object(["request": .string("Again")]), host: host, now: start)
        host.isAlive = false
        #expect(delegation.turnCompleted(message: "Again", response: "Done", host: host) == false, "The app speaks it instead")
        #expect(delegation.turnCompleted(message: "Unrelated", response: "Done", host: host) == false)

        host.isAlive = true
        delegation.handleToolCall(name: "ask_hermes", callID: "c", arguments: .object(["request": .string("Third")]), host: host, now: start)
        delegation.failActiveConsult("the voice session restarted", host: host)
        #expect(host.notes.last == "Status (do not read out): the voice session restarted")
        #expect(!delegation.consultActive)
    }

    @Test func argumentsReadLikeHermes() {
        #expect(VoiceLiveDelegation.argument("request", in: .object(["request": .number(42)])) == "42")
        #expect(VoiceLiveDelegation.argument("request", in: .object(["request": .number(1.5)])) == "1.5")
        #expect(VoiceLiveDelegation.argument("request", in: .object(["request": .bool(true)])) == "True")
        #expect(VoiceLiveDelegation.argument("request", in: .object(["request": .bool(false)])) == "")
        #expect(VoiceLiveDelegation.argument("request", in: .string("not json")) == "")
        #expect(VoiceLiveDelegation.argument("request", in: nil) == "")
    }

    @Test func shortAnswersAreSaidWhole() {
        #expect(VoiceLiveDelegation.spokenReply("It's  sunny.\n\nTwenty degrees.") == "It's sunny. Twenty degrees.")
        let ninety = Array(repeating: "word", count: 90).joined(separator: " ")
        #expect(VoiceLiveDelegation.spokenReply(ninety) == ninety)
    }

    @Test func longAnswersAreCutToTheirOpeningAndKeepTheQuestion() {
        let sentence = "One two three four five six seven eight nine ten."
        let text = Array(repeating: sentence, count: 11).joined(separator: " ") + " Shall I book it?"
        let spoken = VoiceLiveDelegation.spokenReply(text)
        #expect(spoken == Array(repeating: sentence, count: 6).joined(separator: " ")
                + " The full answer is in the chat. Shall I book it?")
        #expect(VoiceLiveDelegation.words(spoken).count <= VoiceLiveDelegation.spokenWordCap)
    }

    @Test func aLongRunOnSentenceKeepsItsOpeningWords() {
        let text = (1...100).map { "w\($0)," }.joined(separator: " ")
        let expected = String((1...60).map { "w\($0)," }.joined(separator: " ").dropLast()) + "… The full answer is in the chat."
        #expect(VoiceLiveDelegation.spokenReply(text) == expected)
    }

    @Test func aSingleLongQuestionStaysWithinCapWithoutDuplication() {
        let words = (1...100).map { "q\($0)" }.joined(separator: " ") + "?"
        let spoken = VoiceLiveDelegation.spokenReply(words)
        let spokenWords = VoiceLiveDelegation.words(spoken)
        #expect(spokenWords.count <= VoiceLiveDelegation.spokenWordCap)
        #expect(spoken.contains(VoiceLiveDelegation.fullAnswerPointer))
        // Opening words appear exactly once (no duplication of the question after the pointer).
        let q1Count = spokenWords.filter { $0 == "q1" }.count
        #expect(q1Count == 1)
        #expect(spoken.contains("q60…?"))
        #expect(!spoken.contains("q61"))
    }

    @Test func aLongQuestionAfterOpeningSentencesStaysWithinCap() {
        let opening = (1...5).map { idx in
            "Sentence \(idx) has three four five six seven eight nine ten."
        }.joined(separator: " ")
        let longQuestion = "Should we " + (1...60).map { "option\($0)" }.joined(separator: " ") + "?"
        let spoken = VoiceLiveDelegation.spokenReply(opening + " " + longQuestion)
        let spokenWords = VoiceLiveDelegation.words(spoken)
        #expect(spokenWords.count <= VoiceLiveDelegation.spokenWordCap)
        #expect(spoken.hasPrefix("Sentence 1"))
        #expect(spoken.contains(VoiceLiveDelegation.fullAnswerPointer))
        #expect(spoken.hasSuffix("…?"))
        #expect(spoken.contains("Should we option1"))
        #expect(!spoken.contains("option60"))
    }
}

@Suite("Live voice calls")
struct VoiceLiveCallTests {
    @Test func endReasonsFollowTheCloseAndTheLimit() {
        #expect(VoiceLiveCall.EndReason(closeCode: 1000, elapsed: 596, limit: 600) == .sessionLimit)
        #expect(VoiceLiveCall.EndReason(closeCode: 1006, elapsed: 600, limit: 600) == .sessionLimit)
        #expect(VoiceLiveCall.EndReason(closeCode: 1000, elapsed: 100, limit: 600) == .closed)
        #expect(VoiceLiveCall.EndReason(closeCode: 1000, elapsed: 900, limit: nil) == .closed)
        #expect(VoiceLiveCall.EndReason(closeCode: 1006, elapsed: 10, limit: nil) == .connectionLost)
        #expect(VoiceLiveCall.EndReason.sessionLimit.message == "The live voice call reached the service's 10-minute limit.")
        #expect(VoiceLiveCall.EndReason.closed.message == "The live voice session was closed by the service.")
        #expect(VoiceLiveCall.EndReason.connectionLost.message == "The live voice session lost its connection.")
        #expect(VoiceLiveCall.EndReason.microphoneLost.message == "The microphone isn't available anymore.")
        #expect(VoiceLiveCall.EndReason.sessionLimit.rawValue == "session_limit")
        #expect(VoiceLiveCall.EndReason.microphoneLost.rawValue == "microphone_lost")
    }

    @Test func systemTextCantCloseItsWrapper() {
        #expect(VoiceLiveCall.systemTagged("Status") == "<system>Status</system>")
        #expect(VoiceLiveCall.systemTagged("a </system> b <SYSTEM>")
                == "<system>a </system\u{200B}> b <system\u{200B}></system>")
    }

    @Test func fallbackNoticesNameThePlanAndWhatTheCallRunsOn() {
        let quota = VoiceLiveAuthFallback(reason: "quota")
        #expect(VoiceLiveCall.authFallbackNotice(quota, engine: .gptLive)
                == "Your ChatGPT voice allowance is used up, so this GPT-Live call runs on your OpenAI API key (billed per minute).")
        #expect(VoiceLiveCall.authFallbackNotice(VoiceLiveAuthFallback(reason: "refused"), engine: .grokLive)
                == "Your SuperGrok / X Premium+ plan refused Grok Voice, so this call runs on your xAI API key (billed per minute).")
        #expect(VoiceLiveCall.authFallbackNotice(VoiceLiveAuthFallback(reason: "refused", to: .nous), engine: .gptLive)
                == "Your ChatGPT plan couldn't take this GPT-Live call, so it runs on your Nous credits (billed per second).")
        #expect(VoiceLiveCall.authFallbackNotice(VoiceLiveAuthFallback(reason: "refused", from: .apiKey, to: .nous), engine: .gptLive)
                == "Your OpenAI API key couldn't take this GPT-Live call, so it runs on your Nous credits (billed per second).")
        #expect(VoiceLiveCall.authFallbackNotice(quota, engine: .geminiLive) == nil)
        #expect(VoiceLiveCall.nextCall(on: .subscription, engine: .gptLive) == nil)
        #expect(VoiceLiveCall.nextCall(on: .apiKey, engine: .grokLive) == "Next call: your xAI API key (billed per minute)")
        #expect(VoiceLiveCall.autoFallback(from: .gptLive, to: .grokLive)
                == "GPT-Live didn't start with your OpenAI account, so Auto is using Grok Voice for this call.")
    }

    @Test func callProblemsSayWhatToFix() throws {
        let rejected = try #require(Problem.liveCall(
            APIKeyRejected(status: 502, message: "OpenAI rejected the API key.", key: "OPENAI_API_KEY"), engine: .gptLive))
        #expect(rejected.id == "voice.liveKeyRejected")
        #expect(rejected.headline == "OpenAI rejected the key")
        #expect(rejected.fix == ["Replace OPENAI_API_KEY on the gateway, then call again."])
        #expect(rejected.actions == [.addKey, .tryAgain])
        #expect(rejected.status == "Key rejected")

        let missing = try #require(Problem.liveCall(BackendClient.Failure.http(503, "no Gemini API key"), engine: .geminiLive))
        #expect(missing.id == "voice.liveNoKey")
        #expect(missing.headline == "Gemini Live isn't set up")
        #expect(missing.actions == [.addKey, .checkAgain])

        #expect(Problem.liveCall(BackendClient.Failure.http(502, "refused"), engine: .grokLive)?.id == "voice.liveRefused")
        #expect(Problem.liveCall(BackendClient.Failure.http(400, "unknown live voice engine: 'x'"), engine: .grokLive)?.id
                == "voice.liveBadRequest")
        #expect(Problem.liveCall(VoiceLiveError.hostNotAllowed(.grokLive), engine: .grokLive)?.headline == "Grok Voice didn't answer")
        #expect(Problem.liveCall(BackendClient.Failure.http(500, "boom"), engine: .gptLive) == nil)

        #expect(Problem.liveCallEnded(.connectionLost).tone == .error)
        #expect(Problem.liveCallEnded(.sessionLimit).tone == .warning)
        #expect(Problem.liveCallEnded(.closed).cause == "The live voice session was closed by the service.")
        #expect(Problem.dictationBusy(.liveSocket).headline == "Dictation is off during a call")
    }

    @Test func aSocketCallHoldsTheAudioLikeTalk() {
        #expect(AudioRole.liveSocket.isCall)
        #expect(AudioRole.liveSocket.usesMicrophone)
        #expect(AudioRole.liveSocket > .talk)
        #expect(AudioRole.playback.whenPreempted(by: .liveSocket) == .stop)
        #expect(AudioRole.listen.whenPreempted(by: .liveSocket) == .stop)
        #expect(AudioRole.talk.whenPreempted(by: .liveSocket) == .pause)
        #expect(AudioSessionProfile.for(.liveSocket) == AudioSessionProfile.for(.talk))
    }

    @Test func spokenAsidesRideOnSubmitsAndCorrections() {
        let live: JSONValue = .object(["spoken": .bool(true), "mode": .string("live")])
        #expect(VoiceTurn(isVoiceTurn: false, aside: .live).submitParams == ["surface": .string("voice-live"), "voice_aside": live])
        #expect(VoiceTurn(isVoiceTurn: false, interrupted: true).submitParams["interrupted"] == .bool(true))
        // Steer and redirect take text and voice_aside only: any other key is refused with 4000.
        let correction = VoiceTurn.correctionParams(["text": .string("Make it Rome")], aside: .chained)
        #expect(correction == [
            "text": .string("Make it Rome"),
            "voice_aside": .object(["spoken": .bool(true), "mode": .string("chained")]),
        ])
        #expect(correction["interrupted"] == nil)
    }
}

@Suite("Live voice setup")
struct VoiceLiveSetupTests {
    private func facts(_ live: VoiceLiveStatus?) -> VoiceFacts {
        var facts = VoiceFacts()
        facts.live = live
        return facts
    }

    private func status(_ facts: VoiceFacts, profile: String? = nil) -> SetupStatus {
        VoiceSetupRules.liveCall(facts, device: "iPhone", profile: profile)
    }

    private let grokReady = VoiceLiveStatus(mode: "grok-live", available: true, selected: "auto", engines: [
        .grokLive: .init(available: true, voice: "ara", hasAPIKey: true),
    ])

    @Test func theCallIsListedOnlyWhenHermesReportsLiveVoice() {
        #expect(!VoiceSetupRules.statuses(facts(nil), device: "iPhone").contains { $0.id == "voice.call" })
        #expect(VoiceSetupRules.statuses(facts(grokReady), device: "iPhone").map(\.id).prefix(2) == ["voice.talk", "voice.call"])
    }

    @Test func aReadyEngineShowsItsVoice() {
        let ready = status(facts(grokReady))
        #expect(ready.state == .ready)
        #expect(ready.detail == "Grok Voice · Ara")
        #expect(ready.title == "Live voice call")
        let chained = status(facts(VoiceLiveStatus(mode: "chained", available: true, selected: "chained")))
        #expect(chained.state == .ready)
        #expect(chained.detail == "Off · Talk uses Hermes Voice")
    }

    @Test func theMicrophoneAndBotModeComeFirst() {
        var noMic = facts(grokReady)
        noMic.microphoneAllowed = false
        #expect(status(noMic).state == .notSetUp)
        #expect(status(noMic).fix == .openSettings)
        #expect(status(noMic).detail == "The microphone is off for Hermes on this iPhone.")

        var noBotMode = facts(grokReady)
        noBotMode.botModeConnected = false
        #expect(status(noBotMode).state == .notSetUp)
        #expect(status(noBotMode).fix == .linkBotMode)
        #expect(status(facts(nil)).fix == .linkBotMode)
    }

    @Test func noEngineThatCanStartIsNotSetUp() {
        let none = status(facts(VoiceLiveStatus(
            mode: "chained", available: false, reason: "no live voice credentials", selected: "auto",
            engines: [.gptLive: .init(available: false, reason: "no live voice credentials")]
        )),
                          profile: "work")
        #expect(none.id == "voice.call@work")
        #expect(none.state == .notSetUp)
        #expect(none.detail == "no live voice credentials")
        #expect(none.steps.compactMap(\.command) == ["hermes -p work config set OPENAI_API_KEY <your key>", "hermes -p work model"])

        let eleven = status(facts(VoiceLiveStatus(mode: "elevenlabs-live", available: false, reason: "no ElevenLabs API key")))
        #expect(eleven.state == .notSetUp)
        #expect(eleven.detail == "no ElevenLabs API key")
        #expect(eleven.steps.compactMap(\.command) == ["hermes config set ELEVENLABS_API_KEY <your key>"], "No sign-in to offer")
    }

    @Test func aRejectedKeyIsPartlySetUp() {
        var rejected = facts(grokReady)
        rejected.liveKeysRejected = [.grokLive: APIKeyRejected(status: 502, message: "xAI rejected the key", key: nil)]
        let status = status(rejected)
        #expect(status.state == .limited)
        #expect(status.detail == "xAI rejected XAI_API_KEY")
        #expect(status.steps.compactMap(\.command) == ["hermes config set XAI_API_KEY <your key>"])
    }

    @Test func aGeminiKeyWithNoLiveModelIsPartlySetUp() throws {
        var gemini = facts(VoiceLiveStatus(mode: "gemini-live", available: true, engines: [.geminiLive: .init(available: true, hasAPIKey: true)]))
        gemini.geminiModels = GeminiLiveModels(json: try json(#"{"available":true,"models":[]}"#))
        #expect(status(gemini).state == .limited)
        #expect(status(gemini).detail == "The Gemini key reaches no Live model")
        #expect(status(gemini).fix == SetupFix(title: "Add Key…"))
        #expect(status(gemini).fallback?.hasPrefix("Talk uses Hermes Voice") == true)
        gemini.geminiModels = GeminiLiveModels(json: try json(#"{"available":true,"models":[{"id":"gemini-3.8-live"}]}"#))
        #expect(status(gemini).state == .ready)
        #expect(status(gemini).detail == "Gemini Live · Kore")
    }

    @Test func nousCreditsArePartlySetUpAndOlderHermesCantRelease() throws {
        let realV104Status = VoiceLiveStatus(json: try json(#"{"mode":"gpt-live","available":true,"engines":{"gpt-live":{"available":true,"auth":"nous","voice":"cedar"}}}"#))
        // GET /status never sends release_id; before a session observes lack of release, do not claim update is required.
        let unverified = status(facts(realV104Status))
        #expect(unverified.state == .limited)
        #expect(unverified.detail == "GPT-Live · Cedar · Nous credits")
        #expect(unverified.fallback == "Calls run on your Nous subscription's credits, billed per second.")
        #expect(!unverified.steps.contains(.updateHermes))

        // Session observed a release_id: confirmed supported.
        var confirmedFacts = facts(realV104Status)
        confirmedFacts.liveReleaseSupported = true
        let confirmed = status(confirmedFacts)
        #expect(confirmed.fallback == "Calls run on your Nous subscription's credits, billed per second.")
        #expect(!confirmed.steps.contains(.updateHermes))

        // Session observed no release_id on a Nous call (real v1.0.3): now warn that hang-up won't release.
        var v103Observed = facts(realV104Status)
        v103Observed.liveReleaseSupported = false
        let v103 = status(v103Observed)
        #expect(v103.state == .limited)
        #expect(v103.fallback?.hasSuffix("and this Hermes can't end a session when you hang up.") == true)
        #expect(v103.steps.suffix(2) == [.updateHermes, .restartGateway])

        // Pre-1.0.3 (no engines object at all): definitely cannot release.
        let older = status(facts(VoiceLiveStatus(json: try json(#"{"mode":"gpt-live","available":true,"auth":"nous","voice":"marin"}"#))))
        #expect(older.state == .limited)
        #expect(older.detail == "GPT-Live · Marin · Nous credits")
        #expect(older.fallback?.hasSuffix("and this Hermes can't end a session when you hang up.") == true)
        #expect(older.steps.suffix(2) == [.updateHermes, .restartGateway])
    }

    @Test func failedLiveStatusAndGeminiModelsProduceErrors() {
        var failedStatus = VoiceFacts()
        failedStatus.liveStatusError = "Voice live status failed"
        let statusResult = status(failedStatus)
        #expect(statusResult.state == .unknown)
        #expect(statusResult.detail?.contains("Voice live status failed") == true)

        var failedGemini = facts(VoiceLiveStatus(mode: "gemini-live", available: true, engines: [
            .geminiLive: .init(available: true, hasAPIKey: true),
        ]))
        failedGemini.geminiModelsError = "Gemini model list failed"
        let geminiResult = status(failedGemini)
        #expect(geminiResult.state == .limited)
        #expect(geminiResult.detail?.contains("Gemini model list failed") == true)
        // The call asks for the configured model itself, so Gemini still answers, as the card says.
        #expect(geminiResult.fallback == "Talk still uses Gemini Live for calls.")
        #expect(failedGemini.enginesThatCantStart.isEmpty)
    }

    /// Talk as Setup and the health strip list it, and what the Call voice card says answers.
    private func talk(_ facts: VoiceFacts) throws -> SetupStatus {
        let statuses = VoiceSetupRules.consolidatedStatuses(facts, device: "iPhone")
        #expect(!statuses.contains { $0.id == "voice.call" })
        return try #require(statuses.first { $0.id == "voice.talk" })
    }

    private func answers(_ facts: VoiceFacts, saved: String = "auto") -> VoiceCallPlan.Answers {
        VoiceCallPlan(state: .ready(listsEngines: true), live: facts.live, savedMode: saved, usesHermesVoiceHere: false,
                      cantStart: facts.enginesThatCantStart).answers
    }

    private func autoFacts(ready: [VoiceLiveEngine]) -> VoiceFacts {
        facts(VoiceLiveStatus(mode: "gpt-live", available: true, selected: "auto", engines: Dictionary(
            uniqueKeysWithValues: VoiceLiveEngine.allCases.map { ($0, .init(available: ready.contains($0), hasAPIKey: ready.contains($0))) })))
    }

    private let refused = APIKeyRejected(status: 502, message: "OpenAI rejected the key", key: "OPENAI_API_KEY")

    @Test func autoWalksPastARefusedKeyAndTalkNamesTheEngineThatAnswers() throws {
        var auto = autoFacts(ready: [.gptLive, .grokLive])
        #expect(try talk(auto).state == .ready)
        #expect(try talk(auto).detail == "Auto · GPT-Live, 2 of 4 engines")

        auto.liveKeysRejected = [.gptLive: refused]
        #expect(answers(auto) == .live(.grokLive))
        let status = try talk(auto)
        #expect(status.state == .limited)
        #expect(status.detail == "OpenAI rejected OPENAI_API_KEY")
        #expect(status.fallback == "Until that's fixed, Auto uses Grok Voice for calls.")
        #expect(status.fix == SetupFix(title: "Add Key…"))
    }

    @Test func autoWithEveryKeyRefusedFallsBackToHermesVoice() throws {
        var auto = autoFacts(ready: [.gptLive])
        auto.liveKeysRejected = [.gptLive: refused]
        #expect(answers(auto) == .hermesVoice(.noneReady))
        #expect(try talk(auto).state == .limited)
        #expect(try talk(auto).fallback?.hasPrefix("Talk uses Hermes Voice") == true)
    }

    @Test func aChosenEngineWithARefusedKeyFallsBackToHermesVoiceAlthoughAnotherIsReady() throws {
        var chosen = facts(VoiceLiveStatus(mode: "gpt-live", available: true, selected: "gpt-live", engines: [
            .gptLive: .init(available: true, hasAPIKey: true), .grokLive: .init(available: true, hasAPIKey: true),
        ]))
        chosen.liveKeysRejected = [.gptLive: refused]
        #expect(answers(chosen, saved: "gpt-live") == .hermesVoice(.engineNotReady(.gptLive)))
        #expect(try talk(chosen).fallback?.hasPrefix("Talk uses Hermes Voice") == true)
    }

    @Test func theReadyCountLeavesOutEnginesThatCantStart() throws {
        var auto = autoFacts(ready: [.gptLive, .grokLive, .geminiLive])
        auto.liveKeysRejected = [.grokLive: refused]
        auto.geminiModels = GeminiLiveModels(json: try json(#"{"available":true,"models":[]}"#))
        #expect(auto.enginesThatCantStart == [.grokLive, .geminiLive])
        #expect(try talk(auto).state == .ready)
        #expect(try talk(auto).detail == "Auto · GPT-Live, 1 of 4 engines")
    }

    @Test func aFailedLiveStatusIsTalksOwn() throws {
        var failed = VoiceFacts()
        failed.liveStatusError = "Voice live status failed"
        #expect(try talk(failed).state == .unknown)
        #expect(try talk(failed).detail?.contains("Voice live status failed") == true)
    }
}

@Suite("Live approval gate")
struct LiveApprovalGateTests {
    @Test func hiddenOverflowingEmptyAndFlaggedCardsStayTapOnly() {
        var gate = LiveApprovalGate()
        let t0 = Date(timeIntervalSince1970: 1_000)
        gate.setCallActive(true)

        // Hidden (background / minimized / another chat)
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: "ls -la",
                                      commandOverflows: false, isForegroundVisible: false), now: t0)
        #expect(!gate.canSpeakApproval(id: "r1"))
        #expect(!gate.canAcceptAllow(id: "r1", now: t0.addingTimeInterval(5)))

        // Absent command
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: "   ",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)
        #expect(!gate.canSpeakApproval(id: "r1"))

        // Overflowing CodeBox
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: "echo hi",
                                      commandOverflows: true, isForegroundVisible: true), now: t0)
        #expect(!gate.canSpeakApproval(id: "r1"))

        // Oversized command (would truncate in chunks)
        let huge = String(repeating: "a", count: LiveApprovalGate.maxSpokenCommandCharacters + 1)
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: huge,
                                      commandOverflows: false, isForegroundVisible: true), now: t0)
        #expect(!gate.canSpeakApproval(id: "r1"))

        // Flagged (smart_denied)
        gate.updatePresentation(.init(requestID: "r1", isFlagged: true, visibleCommand: "rm -rf /tmp/x",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)
        #expect(!gate.canSpeakApproval(id: "r1"))

        // Fully visible foreground command
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)
        #expect(gate.canSpeakApproval(id: "r1"))
        #expect(!gate.canAcceptAllow(id: "r1", now: t0.addingTimeInterval(1.9)))
        #expect(gate.canAcceptAllow(id: "r1", now: t0.addingTimeInterval(2.0)))

        // Disappearance resets the 2 s reading clock
        gate.updatePresentation(nil, now: t0.addingTimeInterval(2.5))
        gate.updatePresentation(.init(requestID: "r1", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(3.0))
        #expect(!gate.canAcceptAllow(id: "r1", now: t0.addingTimeInterval(4.5)))
        #expect(gate.canAcceptAllow(id: "r1", now: t0.addingTimeInterval(5.0)))
    }

    @Test func replacementSwapToolArgumentOverlapReplayAndHangUpAreRejected() {
        var gate = LiveApprovalGate()
        let t0 = Date(timeIntervalSince1970: 2_000)
        gate.setCallActive(true)
        gate.updatePresentation(.init(requestID: "A", isFlagged: false, visibleCommand: "ls",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)

        // Tool-only "yes" (model argument) never authorizes even after reading delay.
        gate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(3))
        #expect(gate.consumeApprovalDecision(.allow, source: .modelToolArgument, utteranceID: 1, now: t0.addingTimeInterval(3.2)) == nil)

        // Replacement A -> B mid-speech rejects BOTH allow and deny for B.
        gate.noteSpeechStarted(utteranceID: 2, now: t0.addingTimeInterval(3.5))
        gate.updatePresentation(.init(requestID: "B", isFlagged: false, visibleCommand: "rm foo",
                                      commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(3.7))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(6.0)) == nil)
        #expect(gate.consumeApprovalDecision(.deny, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(6.0)) == nil)

        // Overlap: user started speaking before card C appeared.
        gate.updatePresentation(nil, now: t0.addingTimeInterval(6.5))
        gate.noteSpeechStarted(utteranceID: 3, now: t0.addingTimeInterval(6.6))
        gate.updatePresentation(.init(requestID: "C", isFlagged: false, visibleCommand: "pwd",
                                      commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(6.7))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 3, now: t0.addingTimeInterval(9.0)) == nil)

        // Genuine fresh speech for C after 2 s succeeds once, then replay fails.
        gate.noteSpeechStarted(utteranceID: 4, now: t0.addingTimeInterval(9.1))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 4, now: t0.addingTimeInterval(9.3)) == "C")
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 4, now: t0.addingTimeInterval(9.4)) == nil)

        // Late callback after hang-up is rejected.
        gate.updatePresentation(.init(requestID: "D", isFlagged: false, visibleCommand: "echo ok",
                                      commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(10))
        gate.noteSpeechStarted(utteranceID: 5, now: t0.addingTimeInterval(12.5))
        gate.setCallActive(false)
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 5, now: t0.addingTimeInterval(12.6)) == nil)
    }

    @Test func clarifyUtteranceIsConsumedAtMostOnce() {
        var gate = LiveApprovalGate()
        gate.setCallActive(true)
        gate.updateClarify(id: "c1:0")
        gate.noteSpeechStarted(utteranceID: 10)
        #expect(gate.consumeClarifyUtterance(source: .userSpeech, utteranceID: 10) == "c1:0")
        gate.updateClarify(id: "c1:1")
        // Same utterance cannot answer the next question.
        #expect(gate.consumeClarifyUtterance(source: .userSpeech, utteranceID: 10) == nil)
    }

    @Test func coveredBySheetAndClippedByAncestorResetTimerAndBlockSpokenAllow() {
        let t0 = Date(timeIntervalSince1970: 2_000)
        var gate = LiveApprovalGate()
        gate.setCallActive(true)

        // Card becomes fully visible at t0.
        gate.updatePresentation(.init(requestID: "req-v", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true,
                                      isCovered: false, isClippedByAncestor: false), now: t0)
        #expect(gate.canSpeakApproval(id: "req-v"))
        #expect(gate.canAcceptAllow(id: "req-v", now: t0.addingTimeInterval(2.5)))

        // Opening the transcript sheet covers the card and clears eligibility.
        gate.updatePresentation(.init(requestID: "req-v", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true,
                                      isCovered: true, isClippedByAncestor: false), now: t0.addingTimeInterval(2.6))
        #expect(!gate.canSpeakApproval(id: "req-v"))
        gate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(2.7))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(3.0)) == nil)

        // Dismissing the sheet restarts the 2-second reading clock from t0 + 3.5.
        gate.updatePresentation(.init(requestID: "req-v", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true,
                                      isCovered: false, isClippedByAncestor: false), now: t0.addingTimeInterval(3.5))
        #expect(!gate.canAcceptAllow(id: "req-v", now: t0.addingTimeInterval(5.0)))
        #expect(gate.canAcceptAllow(id: "req-v", now: t0.addingTimeInterval(5.6)))

        // Ancestor ScrollView clips the card off-screen: eligibility resets again.
        gate.updatePresentation(.init(requestID: "req-v", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true,
                                      isCovered: false, isClippedByAncestor: true), now: t0.addingTimeInterval(6.0))
        #expect(!gate.canSpeakApproval(id: "req-v"))
        gate.updatePresentation(.init(requestID: "req-v", isFlagged: false, visibleCommand: "git status",
                                      commandOverflows: false, isForegroundVisible: true,
                                      isCovered: false, isClippedByAncestor: false), now: t0.addingTimeInterval(6.5))
        #expect(!gate.canAcceptAllow(id: "req-v", now: t0.addingTimeInterval(8.0)))
        gate.noteSpeechStarted(utteranceID: 2, now: t0.addingTimeInterval(8.6))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(8.7)) == "req-v")
    }

    @Test func wireToGateRejectsUnverifiedDelayedAndRepeatedInputInBothDialects() {
        let t0 = Date(timeIntervalSince1970: 3_000)
        var gate = LiveApprovalGate()
        gate.setCallActive(true)
        var tracker = LiveSpeechTurnTracker()

        // Card A shown at t0, eligible after 2 s.
        gate.updatePresentation(.init(requestID: "A", isFlagged: false, visibleCommand: "ls",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)

        // 1. Bare frameless input_transcript.added WITHOUT speech_started MUST fail closed.
        var approvedIDs: [String] = []
        let bareFrameless: JSONValue = .object([
            "type": .string("input_transcript.added"),
            "start_ms": .number(100),
            "end_ms": .number(500),
            "item": .object(["text": .string("yes")]),
        ])
        _ = tracker.ingest(rawEvent: bareFrameless, isOverBot: false) { _, _, _ in false }
        let outA: JSONValue = .object([
            "type": .string("output_transcript.added"),
            "item": .object(["text": .string("Okay.")]),
        ])
        _ = tracker.ingest(rawEvent: outA, isOverBot: false) { uid, _, _ in
            if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(3.0)) {
                approvedIDs.append(id)
                return true
            }
            return false
        }
        #expect(approvedIDs.isEmpty)

        // 2. Card B replaces A and becomes eligible for 2 s. A delayed/repeated frameless frame
        //    with the earlier span (100..500) arriving AFTER a new speech_started for B must be
        //    ignored and MUST NOT approve B.
        gate.updatePresentation(.init(requestID: "B", isFlagged: false, visibleCommand: "rm -rf /tmp/x",
                                      commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(4.0))
        let startB: JSONValue = .object(["type": .string("input_audio_buffer.speech_started")])
        for action in tracker.ingest(rawEvent: startB, isOverBot: false, onPersonTurn: { _, _, _ in false }) {
            if case .speechStarted(let uid) = action {
                gate.noteSpeechStarted(utteranceID: uid, now: t0.addingTimeInterval(6.5))
            }
        }
        // Replay/delayed span from A (100..500) is dropped.
        let actionsDelayed = tracker.ingest(rawEvent: bareFrameless, isOverBot: false, onPersonTurn: { _, _, _ in false })
        #expect(actionsDelayed.isEmpty)
        let outB: JSONValue = .object(["type": .string("session.output_transcript.delta"), "delta": .string("Wait")])
        _ = tracker.ingest(rawEvent: outB, isOverBot: false) { uid, _, _ in
            if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(6.8)) {
                approvedIDs.append(id)
                return true
            }
            return false
        }
        #expect(approvedIDs.isEmpty)

        // 3. Genuine live-dialect sequence correlated by item_id: speech_started ->
        //    input_transcript.delta -> output approves B cleanly once (even after the earlier
        //    uncorrelatable empty onset was cleared).
        let startReal: JSONValue = .object([
            "type": .string("input_audio_buffer.speech_started"),
            "item_id": .string("item_real"),
        ])
        for action in tracker.ingest(rawEvent: startReal, isOverBot: false, onPersonTurn: { _, _, _ in false }) {
            if case .speechStarted(let uid) = action {
                gate.noteSpeechStarted(utteranceID: uid, now: t0.addingTimeInterval(7.0))
            }
        }
        let deltaYes: JSONValue = .object([
            "type": .string("session.input_transcript.delta"),
            "item_id": .string("item_real"),
            "delta": .string("yes"),
        ])
        _ = tracker.ingest(rawEvent: deltaYes, isOverBot: false, onPersonTurn: { _, _, _ in false })
        _ = tracker.ingest(rawEvent: outB, isOverBot: false) { uid, _, _ in
            if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(7.2)) {
                approvedIDs.append(id)
                return true
            }
            return false
        }
        #expect(approvedIDs == ["B"])
    }

    @Test func consumedSpokenAnswerSuppressesDelegationInBothEventOrderings() {
        // Ordering 1: output_transcript arrives BEFORE session.delegation.created.
        do {
            var tracker = LiveSpeechTurnTracker()
            _ = tracker.ingest(rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]), isOverBot: false) { _, _, _ in false }
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.input_transcript.delta"), "delta": .string("yes")]), isOverBot: false) { _, _, _ in false }
            var consumedCount = 0
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Got it.")]), isOverBot: false) { _, spoken, _ in
                #expect(spoken == "yes")
                consumedCount += 1
                return true
            }
            let delegationActions = tracker.ingest(rawEvent: .object([
                "type": .string("session.delegation.created"),
                "delegation": .object(["id": .string("del-1")]),
            ]), isOverBot: false) { _, _, _ in false }
            #expect(consumedCount == 1)
            #expect(delegationActions.isEmpty)
        }

        // Ordering 2: session.delegation.created arrives BEFORE output_transcript.
        do {
            var tracker = LiveSpeechTurnTracker()
            _ = tracker.ingest(rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]), isOverBot: false) { _, _, _ in false }
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.input_transcript.delta"), "delta": .string("yes")]), isOverBot: false) { _, _, _ in false }
            var consumedCount = 0
            let delegationActions = tracker.ingest(rawEvent: .object([
                "type": .string("session.delegation.created"),
                "delegation": .object(["id": .string("del-2")]),
            ]), isOverBot: false) { _, spoken, _ in
                #expect(spoken == "yes")
                consumedCount += 1
                return true
            }
            #expect(consumedCount == 1)
            #expect(delegationActions.isEmpty)
            // Following output_transcript does not re-fire onPersonTurn.
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Done.")]), isOverBot: false) { _, _, _ in
                consumedCount += 1
                return true
            }
            #expect(consumedCount == 1)
        }
    }
}

@Suite("Live delegation speech")
struct LiveDelegationSpeechTests {
    typealias FakeActions = LiveDelegationBridgeTests.FakeActions

    private static func reply(_ n: Int) -> String {
        """
        ## Volume \(n)

        **Volume \(n)** has `\(n) GB` free, see [the report](https://example.com/\(n)).

        | Folder | Size |
        |---|---|
        | logs | \(n) MB |
        | photos | \(n * 2) MB |

        ```swift
        let free = volume(\(n)).free
        print(free)
        ```

        - Clear the logs
        - Move the photos
        """
    }

    /// A long chat: `count` questions, each with a settled reply that has code and a table.
    private static func longChat(_ count: Int) -> [TranscriptItem] {
        (0..<count).flatMap { n -> [TranscriptItem] in
            [.user(UserEntry(id: "u\(n)", text: "Check volume \(n)")),
             .assistant(AssistantTurn(id: "t\(n)", answer: reply(n)))]
        }
    }

    private static func speech(_ answer: String) -> String {
        MarkdownDocument(parsing: answer).spokenScript().text
    }

    /// Observes the chat as Talk does on each change of it.
    private func observe(_ rows: [TranscriptItem], live: String?, bridge: inout LiveDelegationBridge, actions: FakeActions) -> Bool {
        let (settled, lastUserText) = LiveDelegationBridge.settledTurns(in: rows)
        actions.snapshot.settledTurns = settled
        actions.snapshot.liveTurnID = live
        actions.snapshot.liveUserText = live == nil ? nil : lastUserText
        return bridge.sync(snapshot: actions.snapshot, actions: actions)
    }

    private func ask(_ request: String, turnID: String, bridge: inout LiveDelegationBridge, actions: FakeActions) {
        actions.onSpokenReply = Self.speech
        actions.onSubmit = { _, _ in .started(turnID: turnID) }
        bridge.handleToolCall(name: "ask_hermes", callID: "call-\(turnID)",
                              arguments: .object(["request": .string(request)]), actions: actions)
    }

    @Test func settledTurnsKeepTheAnswerAndSkipTheRunningReply() {
        let (turns, lastUserText) = LiveDelegationBridge.settledTurns(in: [
            .user(UserEntry(id: "u1", text: "One")),
            .assistant(AssistantTurn(id: "t1", answer: "**Done**")),
            .notice(Notice(id: "n1", kind: "info", text: "A note")),
            .assistant(AssistantTurn(id: "t2", answer: "Failed", state: .failed("x"))),
            .user(UserEntry(id: "u2", text: "Two")),
            .assistant(AssistantTurn(id: "t3", answer: "Half", state: .stopped)),
            .user(UserEntry(id: "u3", text: "Three")),
            .assistant(AssistantTurn(id: "t4", answer: "Asks", state: .waitingForApproval)),
            .assistant(AssistantTurn(id: "live-1", answer: "So far", state: .streaming)),
        ])
        #expect(turns == [
            .init(id: "t1", userText: "One", answer: "**Done**"),
            .init(id: "t2", userText: "One", answer: "Failed"),
            .init(id: "t3", userText: "Two", answer: "Half", wasInterrupted: true),
        ])
        #expect(lastUserText == "Three")
    }

    @Test func idleCallNeverMakesSpeechFromTheChat() {
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        var rows = Self.longChat(120)
        rows.append(.user(UserEntry(id: "typed", text: "Typed in the chat")))
        // Nobody asked by voice: a typed turn streams and settles while the call is open.
        for words in 1...50 {
            let running = AssistantTurn(id: "live-typed", answer: String(repeating: "word ", count: words), state: .streaming)
            let handled = observe(rows + [.assistant(running)], live: "live-typed", bridge: &bridge, actions: actions)
            #expect(!handled)
        }
        rows.append(.assistant(AssistantTurn(id: "live-typed", answer: Self.reply(500))))
        let handled = observe(rows, live: nil, bridge: &bridge, actions: actions)
        #expect(!handled)
        #expect(actions.speechRequests.isEmpty)
        #expect(actions.spoken.isEmpty)
    }

    @Test func streamingMakesNoSpeechAndTheFinishedReplyIsMadeOnce() {
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        var rows = Self.longChat(120)
        _ = observe(rows, live: nil, bridge: &bridge, actions: actions)
        ask("Check volume 7", turnID: "live-ask", bridge: &bridge, actions: actions)

        // The same words as an older question, so only the turn's id tells them apart.
        rows.append(.user(UserEntry(id: "asked", text: "Check volume 7")))
        let answer = Self.reply(900)
        for end in stride(from: 1, through: answer.count, by: 4) {
            let running = AssistantTurn(id: "live-ask", answer: String(answer.prefix(end)), state: .streaming)
            let handled = observe(rows + [.assistant(running)], live: "live-ask", bridge: &bridge, actions: actions)
            #expect(!handled)
        }
        #expect(actions.speechRequests.isEmpty)

        rows.append(.assistant(AssistantTurn(id: "live-ask", answer: answer)))
        let handled = observe(rows, live: nil, bridge: &bridge, actions: actions)
        #expect(handled)
        #expect(actions.speechRequests == [answer])
        // What is said is what a script made up front would have said: no Markdown left in it.
        #expect(actions.spoken.map(\.0) == [VoiceLiveDelegation.spokenReply(Self.speech(answer))])
        #expect(actions.spoken.first?.0.contains("**") == false)
        #expect(actions.spoken.first?.0.contains("|") == false)

        // Later changes of the chat don't make it again.
        for _ in 0..<20 { _ = observe(rows, live: nil, bridge: &bridge, actions: actions) }
        #expect(actions.speechRequests.count == 1)
        #expect(actions.spoken.count == 1)
    }

    @Test func replyHeldBackByARedirectIsMadeOnceWhenItIsSaid() {
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        ask("Check volume 1", turnID: "live-ask", bridge: &bridge, actions: actions)
        var rows: [TranscriptItem] = [.user(UserEntry(id: "asked", text: "Check volume 1"))]
        _ = observe(rows + [.assistant(AssistantTurn(id: "live-ask", state: .streaming))], live: "live-ask",
                    bridge: &bridge, actions: actions)
        let token = UUID()
        actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
        bridge.handleToolCall(name: "steer_hermes", callID: "steer",
                              arguments: .object(["message": .string("Only the logs")]), actions: actions)

        // The reply settles while Hermes still weighs the steer: it isn't said yet, so not made.
        rows.append(.assistant(AssistantTurn(id: "live-ask", answer: Self.reply(1))))
        let early = observe(rows, live: nil, bridge: &bridge, actions: actions)
        #expect(!early)
        #expect(actions.speechRequests.isEmpty)

        actions.snapshot.redirectResolutions[token] = .dropped
        let handled = observe(rows, live: nil, bridge: &bridge, actions: actions)
        #expect(handled)
        #expect(actions.speechRequests == [Self.reply(1)])
        #expect(actions.spoken.map(\.0) == [VoiceLiveDelegation.spokenReply(Self.speech(Self.reply(1)))])
    }

    @Test func repliesNobodyHearsAreNeverMadeIntoSpeech() {
        enum Ending: CaseIterable { case stopped, cancelled, voiceGone }
        for ending in Ending.allCases {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            ask("Check volume 1", turnID: "live-ask", bridge: &bridge, actions: actions)
            let user = TranscriptItem.user(UserEntry(id: "asked", text: "Check volume 1"))
            _ = observe([user, .assistant(AssistantTurn(id: "live-ask", state: .streaming))], live: "live-ask",
                        bridge: &bridge, actions: actions)
            switch ending {
            case .stopped: break
            case .cancelled: bridge.handleToolCall(name: "cancel_hermes", callID: "cancel", arguments: nil, actions: actions)
            case .voiceGone: actions.isVoiceAlive = false
            }
            let state: AssistantTurn.State = ending == .voiceGone ? .complete : .stopped
            _ = observe([user, .assistant(AssistantTurn(id: "live-ask", answer: Self.reply(1), state: state))], live: nil,
                        bridge: &bridge, actions: actions)
            #expect(actions.speechRequests.isEmpty, "\(ending)")
            #expect(actions.spoken.isEmpty, "\(ending)")
            #expect(!bridge.isConsultActive, "\(ending)")
        }
    }

    /// What one streamed word costs in a long chat, against a script for every reply. The bound is
    /// a ratio measured in the same run, so a busy machine doesn't fail it.
    @Test func streamedWordInALongChatCostsAFractionOfReadingEveryReply() {
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        var rows = Self.longChat(150)
        ask("Check it", turnID: "live-ask", bridge: &bridge, actions: actions)
        rows.append(.user(UserEntry(id: "asked", text: "Check it")))
        rows.append(.assistant(AssistantTurn(id: "live-ask", answer: "So far", state: .streaming)))

        let clock = ContinuousClock()
        let syncs = 200
        let light = clock.measure {
            for _ in 0..<syncs { _ = observe(rows, live: "live-ask", bridge: &bridge, actions: actions) }
        } / syncs
        var scripts = 0
        let everyReply = clock.measure {
            for turn in LiveDelegationBridge.settledTurns(in: rows).turns where !Self.speech(turn.answer).isEmpty { scripts += 1 }
        }
        print("Live call, 150 replies: one streamed word \(light), a script for every reply \(everyReply)")
        #expect(scripts == 150)
        #expect(actions.speechRequests.isEmpty)
        #expect(light * 10 < everyReply)
    }
}

@Suite("Live delegation bridge")
struct LiveDelegationBridgeTests {
    final class FakeActions: LiveDelegationBridge.Actions {
        var snapshot = LiveDelegationBridge.ConversationSnapshot()
        var isVoiceAlive = true
        var lastResponseSpoke = false
        var supportsGatewayRedirect = true

        var submitted: [(String, VoiceAside)] = []
        var updatedQueued: [(UUID, String, VoiceAside)] = []
        var redirected: [(String, String?, String, VoiceAside)] = []
        var cancelledRedirects: [(String?, String?)] = []
        var stopped: [String] = []
        var withdrawn: [UUID] = []
        var markedCancelledHeldTokens: [UUID] = []
        var consumedUnconfirmedCancels: [String] = []
        var toolOutputs: [(String, JSONValue, Bool)] = []
        var spoken: [(String, String?)] = []
        var notes: [(String, String?)] = []
        /// Every reply the bridge asked to turn into speech, in order.
        var speechRequests: [String] = []

        var onSubmit: ((String, VoiceAside) -> LiveDelegationBridge.SubmitOutcome)?
        var onUpdateQueued: ((UUID, String, VoiceAside) -> Bool)?
        var onRedirect: ((String, String, VoiceAside) -> LiveDelegationBridge.RedirectOutcome)?
        var onMarkHeldTokenCancelled: ((UUID) -> Void)?
        var onConsumeUnconfirmedCancel: ((String) -> Void)?
        var onSpokenReply: ((String) -> String)?

        func submitNewDelegation(_ text: String, aside: VoiceAside) -> LiveDelegationBridge.SubmitOutcome {
            submitted.append((text, aside))
            return onSubmit?(text, aside) ?? .submittedWithoutID
        }

        func updateOwnedQueued(id queuedID: UUID, text: String, aside: VoiceAside) -> Bool {
            updatedQueued.append((queuedID, text, aside))
            return onUpdateQueued?(queuedID, text, aside) ?? false
        }

        func redirectOwnedTurn(id turnID: String, delegationID: String?, text: String, aside: VoiceAside) -> LiveDelegationBridge.RedirectOutcome {
            redirected.append((turnID, delegationID, text, aside))
            return onRedirect?(turnID, text, aside) ?? .redirected(token: UUID(), successorID: nil)
        }

        func cancelOwnedRedirects(forTurnID turnID: String?, delegationID: String?) {
            cancelledRedirects.append((turnID, delegationID))
        }

        func stopOwnedTurn(id turnID: String) { stopped.append(turnID) }
        func withdrawOwnedQueued(id queuedID: UUID) {
            withdrawn.append(queuedID)
            snapshot.queuedIDs.remove(queuedID)
        }
        func markHeldTokenCancelled(_ token: UUID) {
            markedCancelledHeldTokens.append(token)
            onMarkHeldTokenCancelled?(token)
        }
        func consumeUnconfirmedCancel(turnID: String) {
            consumedUnconfirmedCancels.append(turnID)
            onConsumeUnconfirmedCancel?(turnID)
        }
        func sendToolOutput(callID: String, output: JSONValue, respond: Bool) { toolOutputs.append((callID, output, respond)) }
        func systemNote(_ text: String, delegationID: String?) { notes.append((text, delegationID)) }
        func spokenReply(for answer: String) -> String {
            speechRequests.append(answer)
            return onSpokenReply?(answer) ?? answer
        }
        func speakVerbatim(_ text: String, delegationID: String?) -> Bool {
            spoken.append((text, delegationID))
            return isVoiceAlive
        }
    }

    @Test func fastStoredReplyAdoptsOnlyNewlySettledOwnedTurn() {
        let actions = FakeActions()
        let olderID = "turn-old"
        actions.snapshot = .init(settledTurns: [.init(id: olderID, userText: "Check weather", answer: "Old rain")])
        let freshID = "turn-new"
        actions.onSubmit = { text, _ in
            actions.snapshot.settledTurns.append(.init(id: freshID, userText: text, answer: "Sunny in Zagreb."))
            return .submittedWithoutID
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-1",
                              arguments: .object(["request": .string("Check weather")]), actions: actions)
        #expect(bridge.activeDelegationID == "del-1")
        let settled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(settled)
        #expect(actions.spoken.count == 1)
        #expect(actions.spoken[0].0 == "Sunny in Zagreb.")
        #expect(actions.spoken[0].1 == "del-1")
        #expect(!bridge.isConsultActive)
    }

    @Test func unrelatedRunningTurnIsNeverSteeredClaimedOrCancelled() {
        let actions = FakeActions()
        let typedTurnID = "live-typed-1"
        let queuedDelegationID = UUID()
        actions.snapshot = .init(liveTurnID: typedTurnID, liveUserText: "Summarize repo")
        actions.onSubmit = { _, _ in
            actions.snapshot.queuedIDs.insert(queuedDelegationID)
            return .queued(queuedID: queuedDelegationID)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-2",
                              arguments: .object(["request": .string("Check inbox")]), actions: actions)
        #expect(actions.redirected.isEmpty)
        #expect(bridge.ownedTurnID == nil)
        #expect(bridge.ownedQueuedID == queuedDelegationID)

        // Unrelated typed turn finishes — bridge must NOT read its reply.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.liveUserText = nil
        actions.snapshot.settledTurns.append(.init(id: typedTurnID, userText: "Summarize repo", answer: "Typed summary"))
        let unrelatedSettled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!unrelatedSettled)
        #expect(actions.spoken.isEmpty)

        // Cancel withdraws ONLY our queued id and never stops the unrelated turn.
        bridge.handleToolCall(name: "cancel_hermes", callID: "c-1", arguments: nil, actions: actions)
        #expect(actions.withdrawn == [queuedDelegationID])
        #expect(actions.stopped.isEmpty)
    }

    @Test func busySecondAskPreservesFirstDelegationID() {
        let actions = FakeActions()
        let firstTurnID = "live-first-1"
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = firstTurnID
            actions.snapshot.liveUserText = text
            return .started(turnID: firstTurnID)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-A",
                              arguments: .object(["request": .string("First task")]), actions: actions)
        #expect(bridge.activeDelegationID == "del-A")

        bridge.handleToolCall(name: "ask_hermes", callID: "del-B",
                              arguments: .object(["request": .string("Second task")]), actions: actions)
        #expect(bridge.activeDelegationID == "del-A")
        #expect(actions.toolOutputs.last?.1["status"]?.stringValue == "busy")
        #expect(actions.submitted.count == 1)
    }

    @Test func cancelThenAskRetiresOldIDAndFollowsNewLiveTurn() {
        let actions = FakeActions()
        let firstTurnID = "live-first"
        let secondTurnID = "live-second"
        var submitCount = 0
        actions.onSubmit = { text, _ in
            submitCount += 1
            let id = submitCount == 1 ? firstTurnID : secondTurnID
            actions.snapshot.liveTurnID = id
            actions.snapshot.liveUserText = text
            return .started(turnID: id)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-1",
                              arguments: .object(["request": .string("Build app")]), actions: actions)
        bridge.handleToolCall(name: "cancel_hermes", callID: "can-1", arguments: nil, actions: actions)
        #expect(actions.stopped == [firstTurnID])
        #expect(bridge.ownedTurnID == nil)
        #expect(bridge.activeDelegationID == nil)

        // New ask starts while old cancelled turn finishes settling.
        bridge.handleToolCall(name: "ask_hermes", callID: "del-2",
                              arguments: .object(["request": .string("Build app")]), actions: actions)
        #expect(bridge.activeDelegationID == "del-2")
        #expect(bridge.ownedTurnID == secondTurnID)

        // Old cancelled turn settles as interrupted — must NOT clobber del-2.
        actions.snapshot.settledTurns.append(.init(id: firstTurnID, userText: "Build app", answer: "Partial", wasInterrupted: true))
        let cancelledSettled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!cancelledSettled)
        #expect(bridge.isConsultActive)
        #expect(bridge.ownedTurnID == secondTurnID)

        // New turn settles cleanly — spoken on del-2.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.settledTurns.append(.init(id: secondTurnID, userText: "Build app", answer: "Build succeeded."))
        let settled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(settled)
        #expect(actions.spoken.count == 1)
        #expect(actions.spoken[0].0 == "Build succeeded.")
        #expect(actions.spoken[0].1 == "del-2")
    }

    @Test func redirectSendsVoiceAsideWithoutInterruptAndFollowsSuccessor() {
        let actions = FakeActions()
        let originalID = "live-berlin"
        let successorID = "live-rome"
        let redirectToken = UUID()
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = originalID
            actions.snapshot.liveUserText = text
            return .started(turnID: originalID)
        }
        actions.onRedirect = { _, _, _ in
            // Mirrors ConversationModel.changeCourse creating a new live turn id asynchronously.
            .redirected(token: redirectToken, successorID: nil)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-r",
                              arguments: .object(["request": .string("Book Berlin")]), actions: actions)
        bridge.handleToolCall(name: "steer_hermes", callID: "st-1",
                              arguments: .object(["message": .string("Make it Rome")]), actions: actions)

        // No preceding stop/interrupt; redirect carried voice_aside(.live) and active delegation id.
        #expect(actions.stopped.isEmpty)
        #expect(actions.redirected.count == 1)
        #expect(actions.redirected[0].0 == originalID)
        #expect(actions.redirected[0].1 == "del-r")
        #expect(actions.redirected[0].2 == "Make it Rome")
        #expect(actions.redirected[0].3 == .live)

        // Old turn settles interrupted, ConversationModel reports the redirect successor id.
        actions.snapshot.settledTurns.append(.init(id: originalID, userText: "Book Berlin", answer: "Checking Berlin", wasInterrupted: true))
        actions.snapshot.liveTurnID = successorID
        actions.snapshot.liveUserText = "Make it Rome"
        actions.snapshot.redirectResolutions[redirectToken] = .succeeded(successorTurnID: successorID)
        let redirectedSettled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!redirectedSettled)
        #expect(bridge.ownedTurnID == successorID)
        #expect(actions.spoken.isEmpty)

        // Successor settles — spoken on del-r.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.settledTurns.append(.init(id: successorID, userText: "Make it Rome", answer: "Booked Rome."))
        let settled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(settled)
        #expect(actions.spoken.count == 1)
        #expect(actions.spoken[0].0 == "Booked Rome.")
        #expect(actions.spoken[0].1 == "del-r")
    }

    @Test func typedTurnWithIdenticalTextAheadOfQueuedAskIsNeverClaimedOrStopped() {
        let actions = FakeActions()
        let typedTurnID = "live-typed-same"
        let queuedID = UUID()
        let promotedTurnID = "live-promoted"
        actions.snapshot = .init(liveTurnID: typedTurnID, liveUserText: "Check status")
        actions.onSubmit = { _, _ in
            actions.snapshot.queuedIDs.insert(queuedID)
            return .queued(queuedID: queuedID)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-q",
                              arguments: .object(["request": .string("Check status")]), actions: actions)
        // Even with identical text on a second typed turn while `queuedID` is still queued,
        // bridge must NOT adopt the typed turn.
        actions.snapshot.liveTurnID = "live-typed-second"
        actions.snapshot.liveUserText = "Check status"
        let beforePromote = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!beforePromote)
        #expect(bridge.ownedTurnID == nil)

        // Only once `queuedID` actually promotes with `promotedFromQueuedID` does bridge own it.
        actions.snapshot.queuedIDs.remove(queuedID)
        actions.snapshot.liveTurnID = promotedTurnID
        actions.snapshot.liveUserText = "Check status"
        actions.snapshot.promotedFromQueuedID = queuedID
        let afterPromote = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!afterPromote)
        #expect(bridge.ownedTurnID == promotedTurnID)
    }

    @Test func redirectWithoutSuccessorDoesNotAdoptFollowingTypedTurn() {
        let actions = FakeActions()
        let originalID = "live-orig"
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = originalID
            actions.snapshot.liveUserText = text
            return .started(turnID: originalID)
        }
        actions.onRedirect = { _, _, _ in .redirected(token: UUID(), successorID: nil) }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-nosuc",
                              arguments: .object(["request": .string("Run check")]), actions: actions)
        bridge.handleToolCall(name: "steer_hermes", callID: "st-nosuc",
                              arguments: .object(["message": .string("Include Mac")]), actions: actions)

        // Redirect never created a successor (stayed on same turn or unresolved), and an
        // unrelated typed turn later starts: bridge must NOT adopt or cancel that typed turn.
        actions.snapshot.liveTurnID = "live-unrelated-typed"
        actions.snapshot.liveUserText = "Write release notes"
        let synced = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!synced)
        #expect(bridge.ownedTurnID != "live-unrelated-typed")
        bridge.handleToolCall(name: "cancel_hermes", callID: "can-nosuc", arguments: nil, actions: actions)
        #expect(!actions.stopped.contains("live-unrelated-typed"))
    }

    @Test func askSteerCancelWhileQueuedWithdrawsAllOwnedEntriesAndPreservesUnrelatedQueue() {
        // Case A: in-place queued update keeps original queued id and delegation id.
        do {
            let actions = FakeActions()
            let unrelatedQueuedID = UUID()
            let askQueuedID = UUID()
            actions.snapshot = .init(liveTurnID: "live-typed", liveUserText: "Typing", queuedIDs: [unrelatedQueuedID])
            actions.onSubmit = { _, _ in
                actions.snapshot.queuedIDs.insert(askQueuedID)
                return .queued(queuedID: askQueuedID)
            }
            actions.onUpdateQueued = { id, _, _ in id == askQueuedID }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-ask",
                                  arguments: .object(["request": .string("Book Berlin")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-1",
                                  arguments: .object(["message": .string("Make it Rome")]), actions: actions)
            #expect(bridge.activeDelegationID == "del-ask")
            #expect(bridge.ownedQueuedIDs == [askQueuedID])
            #expect(actions.updatedQueued.count == 1)
            #expect(actions.submitted.count == 1)

            bridge.handleToolCall(name: "cancel_hermes", callID: "can-1", arguments: nil, actions: actions)
            #expect(actions.withdrawn == [askQueuedID])
            #expect(!actions.withdrawn.contains(unrelatedQueuedID))
        }

        // Case B: fallback second queued entry retains BOTH owned queued ids and original
        // delegation id; cancel withdraws BOTH and preserves unrelated queued work.
        do {
            let actions = FakeActions()
            let unrelatedQueuedID = UUID()
            let askQueuedID = UUID()
            let steerQueuedID = UUID()
            var submitCount = 0
            actions.snapshot = .init(liveTurnID: "live-typed", liveUserText: "Typing", queuedIDs: [unrelatedQueuedID])
            actions.onSubmit = { _, _ in
                submitCount += 1
                let qid = submitCount == 1 ? askQueuedID : steerQueuedID
                actions.snapshot.queuedIDs.insert(qid)
                return .queued(queuedID: qid)
            }
            actions.onUpdateQueued = { _, _, _ in false }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-ask-2",
                                  arguments: .object(["request": .string("Book Berlin")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-2",
                                  arguments: .object(["message": .string("Make it Rome")]), actions: actions)
            #expect(bridge.activeDelegationID == "del-ask-2")
            #expect(bridge.ownedQueuedIDs == [askQueuedID, steerQueuedID])

            bridge.handleToolCall(name: "cancel_hermes", callID: "can-2", arguments: nil, actions: actions)
            #expect(actions.withdrawn == [askQueuedID, steerQueuedID])
            #expect(!actions.withdrawn.contains(unrelatedQueuedID))
        }
    }

    @Test func startGuardBlocksAudioStartAfterHangUp() {
        var guardState = CallStartGuard()
        let token = guardState.beginStart()
        #expect(guardState.isCurrent(token))
        guardState.endCall()
        #expect(!guardState.isCurrent(token))
        let next = guardState.beginStart()
        #expect(!guardState.isCurrent(token))
        #expect(guardState.isCurrent(next))
    }

    @Test func keyValidationRefusesChangedDestinationAndCrossEnginePaths() {
        let wsA = UUID()
        let wsB = UUID()
        let destA = VoiceKeyDestination(workspaceID: wsA, profile: "default", backendIdentity: "http://gw-a:19119")
        let destProfileChanged = VoiceKeyDestination(workspaceID: wsA, profile: "researcher", backendIdentity: "http://gw-a:19119")
        let destBackendChanged = VoiceKeyDestination(workspaceID: wsA, profile: "default", backendIdentity: "http://gw-b:19119")
        let destWorkspaceChanged = VoiceKeyDestination(workspaceID: wsB, profile: "default", backendIdentity: "http://gw-a:19119")

        // Valid env key & valid matching engine config path succeed.
        #expect(VoiceKeyValidation.validate(keyName: "OPENAI_API_KEY", engine: .gptLive, pinned: destA, current: destA) == .saveEnv)
        #expect(VoiceKeyValidation.validate(keyName: "voice.gpt_live.api_key", engine: .gptLive, pinned: destA, current: destA) == .saveConfigPath)

        // Gateway profile, backend, or workspace change while sheet is open is refused.
        for moved in [destProfileChanged, destBackendChanged, destWorkspaceChanged] {
            if case .refused = VoiceKeyValidation.validate(keyName: "OPENAI_API_KEY", engine: .gptLive, pinned: destA, current: moved) {
                // expected
            } else {
                Issue.record("Expected refusal when destination changed to \(moved)")
            }
        }

        // Cross-engine config path is refused (e.g., grok path while targeting gpt-live).
        if case .refused = VoiceKeyValidation.validate(keyName: "voice.grok_live.api_key", engine: .gptLive, pinned: destA, current: destA) {
            // expected
        } else {
            Issue.record("Expected refusal for cross-engine config path")
        }
    }

    @Test func rejectionStorePreservesOnAutomaticRefreshAndClearsOnExplicitCheckAgain() {
        var store = LiveKeyRejectionStore()
        let err = APIKeyRejected(status: 502, message: "Invalid key", key: "OPENAI_API_KEY")
        store.record(err, profile: "", engine: .gptLive)
        store.record(err, profile: "researcher", engine: .grokLive)

        // Automatic background refresh preserves rejections.
        store.prepareForCheck(profile: nil, userInitiated: false)
        #expect(store.rejection(profile: "", engine: .gptLive) == err)
        #expect(store.rejection(profile: "researcher", engine: .grokLive) == err)

        // Explicit Setup overview Check Again (`userInitiated: true`, `profile: nil`) clears all.
        store.prepareForCheck(profile: nil, userInitiated: true)
        #expect(store.rejection(profile: "", engine: .gptLive) == nil)
        #expect(store.rejection(profile: "researcher", engine: .grokLive) == nil)
    }

    @Test func aConnectedCallClearsOnlyItsOwnEnginesRejection() {
        var store = LiveKeyRejectionStore()
        let err = APIKeyRejected(status: 502, message: "Invalid key", key: nil)
        store.record(err, profile: "", engine: .gptLive)
        store.record(err, profile: "", engine: .grokLive)
        store.record(err, profile: "researcher", engine: .gptLive)

        store.clearAfterRepair(profile: "", engine: .gptLive)
        #expect(store.rejections(profile: "") == [.grokLive: err])
        #expect(store.rejections(profile: "researcher") == [.gptLive: err])
    }

    @Test func enginesStateSuppressesSpuriousCredentialRowsWhenUnavailable() {
        let disconnected = VoiceLiveEnginesState.resolve(botModeConnected: false, live: nil, routeMissing: false, statusError: nil)
        #expect(disconnected == .botModeDisconnected)
        #expect(disconnected.listedEngines.isEmpty)

        let missing404 = VoiceLiveEnginesState.resolve(botModeConnected: true, live: nil, routeMissing: true, statusError: nil)
        #expect(missing404 == .routeMissing)
        #expect(missing404.listedEngines.isEmpty)

        let failed500 = VoiceLiveEnginesState.resolve(botModeConnected: true, live: nil, routeMissing: false, statusError: "Voice live status failed")
        #expect(failed500 == .failed("Voice live status failed"))
        #expect(failed500.listedEngines.isEmpty)

        let legacyStatus = VoiceLiveStatus(mode: "gpt-live", available: true, engines: nil)
        let legacyState = VoiceLiveEnginesState.resolve(botModeConnected: true, live: legacyStatus, routeMissing: false, statusError: nil)
        #expect(legacyState == .ready(listsEngines: false))
        #expect(legacyState.listedEngines == [.gptLive])
    }

    @Test func mockSignedInCredentialsDecodeAsSubscriptionAndSelectChatGPTVoice() {
        let json: JSONValue = .object([
            "ok": .bool(true),
            "selected": .string("auto"),
            "mode": .string("gpt-live"),
            "available": .bool(true),
            "greeting": .bool(true),
            "engines": .object([
                "gpt-live": .object([
                    "available": .bool(true),
                    "model": .string("gpt-live-1.1"),
                    "voice": .string("cedar"),
                    "auth": .string("auto"),
                    "credentials": .object(["subscription": .bool(true), "api_key": .bool(false), "nous": .bool(false)]),
                    "source": .string("ChatGPT sign-in"),
                ]),
            ]),
        ])
        let status = VoiceLiveStatus(json: json)
        let gpt = status.engines[.gptLive]
        #expect(gpt?.available == true)
        #expect(gpt?.hasSubscription == true)
        #expect(gpt?.hasAPIKey == false)
        #expect(gpt?.source == "ChatGPT sign-in")
        #expect(gpt?.runsOnNous == false)
    }

    // MARK: - Gate review 3 regressions

    @Test func wireDecodePreservesFramelessItemIdentity() {
        let frameless: JSONValue = .object([
            "type": .string("input_transcript.added"),
            "item": .object(["id": .string("item_abc"), "text": .string("yes")]),
            "start_ms": .number(1200),
            "end_ms": .number(1600),
        ])
        let decoded = VoiceLiveWire.decode(frameless)
        #expect(decoded["type"]?.stringValue == "session.input_transcript.delta")
        #expect(decoded["delta"]?.stringValue == "yes")
        #expect(decoded["item_id"]?.stringValue == "item_abc")
        #expect(decoded["start_ms"]?.truncatedIntValue == 1200)
        #expect(decoded["end_ms"]?.truncatedIntValue == 1600)
    }

    @Test func firstLateTranscriptCrossingRequestsFailsClosedAcrossDialects() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // (a) frameless_bidi item.id mismatch: A starts, output clears empty A, B becomes eligible
        // and starts speech B, then A's first delayed "yes" arrives. Must NOT authorize B; B's own
        // matching "yes" DOES authorize B.
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var answered: [String] = []

            let pA = LiveApprovalGate.Presentation(
                requestID: "req-A", isFlagged: false, visibleCommand: "df -h",
                commandOverflows: false, isForegroundVisible: true
            )
            gate.updatePresentation(pA, now: t0)
            let startA = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_audio_buffer.speech_started"),
                    "item_id": .string("item_A"),
                    "audio_start_ms": .number(1000),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(3),
                onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uidA) = startA.first {
                gate.noteSpeechStarted(utteranceID: uidA, now: t0.addingTimeInterval(3))
            }
            // Output arrives before A's transcript, clearing empty turn A.
            _ = tracker.ingest(
                rawEvent: .object([
                    "type": .string("output_transcript.added"),
                    "item": .object(["text": .string("Next approval.")]),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(4),
                onPersonTurn: { _, _, _ in false }
            )
            // Card B appears and passes its reading delay, then speech B starts.
            let pB = LiveApprovalGate.Presentation(
                requestID: "req-B", isFlagged: false, visibleCommand: "ls -la",
                commandOverflows: false, isForegroundVisible: true
            )
            gate.updatePresentation(pB, now: t0.addingTimeInterval(5))
            let startB = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_audio_buffer.speech_started"),
                    "item_id": .string("item_B"),
                    "audio_start_ms": .number(8000),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(8),
                onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uidB) = startB.first {
                gate.noteSpeechStarted(utteranceID: uidB, now: t0.addingTimeInterval(8))
            }
            // A's first delayed "yes" arrives with item_A: must be rejected without touching B.
            let lateA = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_transcript.added"),
                    "item": .object(["id": .string("item_A"), "text": .string("yes")]),
                    "start_ms": .number(1100),
                    "end_ms": .number(1400),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(8.2),
                onPersonTurn: { _, _, _ in false }
            )
            #expect(lateA.isEmpty)
            // Now B's valid "yes" arrives and settles through output -> authorizes req-B.
            _ = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_transcript.added"),
                    "item": .object(["id": .string("item_B"), "text": .string("yes")]),
                    "start_ms": .number(8100),
                    "end_ms": .number(8400),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(8.5),
                onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object([
                    "type": .string("output_transcript.added"),
                    "item": .object(["text": .string("Running.")]),
                ]),
                isOverBot: false,
                now: t0.addingTimeInterval(9),
                onPersonTurn: { uid, _, _ in
                    if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(9)) {
                        answered.append(id)
                        return true
                    }
                    return false
                }
            )
            #expect(answered == ["req-B"])
        }

        // (b) frameless_bidi audio_start_ms / start_ms check (no item_id): A's pre-onset span is
        // rejected even when its span was never seen before.
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var answered: [String] = []

            let pB = LiveApprovalGate.Presentation(
                requestID: "req-B", isFlagged: false, visibleCommand: "ls -la",
                commandOverflows: false, isForegroundVisible: true
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "audio_start_ms": .number(1000)]),
                isOverBot: false, now: t0, onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("output_transcript.added"), "item": .object(["text": .string("Okay")])]),
                isOverBot: false, now: t0.addingTimeInterval(1), onPersonTurn: { _, _, _ in false }
            )
            gate.updatePresentation(pB, now: t0.addingTimeInterval(2))
            let startB = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "audio_start_ms": .number(5000)]),
                isOverBot: false, now: t0.addingTimeInterval(5), onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uidB) = startB.first {
                gate.noteSpeechStarted(utteranceID: uidB, now: t0.addingTimeInterval(5))
            }
            // A's first delayed "yes" predates audio_start_ms 5000.
            let lateSpan = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_transcript.added"),
                    "item": .object(["text": .string("yes")]),
                    "start_ms": .number(1200),
                    "end_ms": .number(1600),
                ]),
                isOverBot: false, now: t0.addingTimeInterval(5.1), onPersonTurn: { _, _, _ in false }
            )
            #expect(lateSpan.isEmpty)
            // B's real span >= 5000 succeeds.
            _ = tracker.ingest(
                rawEvent: .object([
                    "type": .string("input_transcript.added"),
                    "item": .object(["text": .string("yes")]),
                    "start_ms": .number(5100),
                    "end_ms": .number(5500),
                ]),
                isOverBot: false, now: t0.addingTimeInterval(5.5), onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("output_transcript.added"), "item": .object(["text": .string("Done")])]),
                isOverBot: false, now: t0.addingTimeInterval(6),
                onPersonTurn: { uid, _, _ in
                    if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(6)) {
                        answered.append(id)
                        return true
                    }
                    return false
                }
            )
            #expect(answered == ["req-B"])
        }

        // (c) Ambiguous bare live delta after an earlier cleared empty onset fails closed.
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var seenUID: UInt64? = 999

            _ = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]),
                isOverBot: false, now: t0, onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Wait")]),
                isOverBot: false, now: t0.addingTimeInterval(1), onPersonTurn: { _, _, _ in false }
            )
            let pB = LiveApprovalGate.Presentation(
                requestID: "req-B", isFlagged: false, visibleCommand: "ls",
                commandOverflows: false, isForegroundVisible: true
            )
            gate.updatePresentation(pB, now: t0.addingTimeInterval(2))
            let startB = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]),
                isOverBot: false, now: t0.addingTimeInterval(5), onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uidB) = startB.first {
                gate.noteSpeechStarted(utteranceID: uidB, now: t0.addingTimeInterval(5))
            }
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.input_transcript.delta"), "delta": .string("yes")]),
                isOverBot: false, now: t0.addingTimeInterval(5.2), onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Hmm")]),
                isOverBot: false, now: t0.addingTimeInterval(5.5),
                onPersonTurn: { uid, _, _ in
                    seenUID = uid
                    return false
                }
            )
            #expect(seenUID == nil)
        }

        // (d) Valid live dialect spoken answer (item_id match AND clean uncontested live dialect).
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var answered: [String] = []
            let p = LiveApprovalGate.Presentation(
                requestID: "req-live", isFlagged: false, visibleCommand: "df -h",
                commandOverflows: false, isForegroundVisible: true
            )
            gate.updatePresentation(p, now: t0)
            let started = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("live_1")]),
                isOverBot: false, now: t0.addingTimeInterval(3), onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uid) = started.first {
                gate.noteSpeechStarted(utteranceID: uid, now: t0.addingTimeInterval(3))
            }
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("live_1"), "delta": .string("yes")]),
                isOverBot: false, now: t0.addingTimeInterval(3.2), onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("OK")]),
                isOverBot: false, now: t0.addingTimeInterval(3.5),
                onPersonTurn: { uid, _, _ in
                    if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(3.5)) {
                        answered.append(id)
                        return true
                    }
                    return false
                }
            )
            #expect(answered == ["req-live"])
        }
    }

    @Test func speechOnsetOverlapIsPreservedAcrossFollowingDeltas() {
        var tracker = LiveSpeechTurnTracker()
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("ov_1")]),
            isOverBot: true,
            onPersonTurn: { _, _, _ in false }
        )
        // Bot stopped speaking before the first transcript delta arrived (`isOverBot: false`):
        // overlap detected at onset must NOT be overwritten to `false`.
        let wordActions = tracker.ingest(
            rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("ov_1"), "delta": .string("yes")]),
            isOverBot: false,
            onPersonTurn: { _, _, _ in false }
        )
        #expect(wordActions == [.userWords(delta: "yes", fullHeard: "yes", heardOverBot: true)])
        #expect(tracker.heardOverBot == true)

        var reportedOverBot = false
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Okay")]),
            isOverBot: false,
            onPersonTurn: { _, _, overBot in
                reportedOverBot = overBot
                return false
            }
        )
        #expect(reportedOverBot == true)
    }

    @Test func coveringCardAfterEligibilityInvalidatesInFlightSpeechAndRequiresFreshPresentation() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var gate = LiveApprovalGate()
        gate.setCallActive(true)
        let visible = LiveApprovalGate.Presentation(
            requestID: "req-cover", isFlagged: false, visibleCommand: "df -h /volume1",
            commandOverflows: false, isForegroundVisible: true, isCovered: false
        )
        let covered = LiveApprovalGate.Presentation(
            requestID: "req-cover", isFlagged: false, visibleCommand: "df -h /volume1",
            commandOverflows: false, isForegroundVisible: true, isCovered: true
        )

        gate.updatePresentation(visible, now: t0)
        // Past reading delay; user begins speaking.
        gate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(3))
        // Inspector overlay or confirmation alert opens BEFORE speech settles.
        gate.updatePresentation(covered, now: t0.addingTimeInterval(3.2))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(3.5)) == nil)
        #expect(gate.consumeApprovalDecision(.deny, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(3.5)) == nil)

        // Cover closes BEFORE utterance 1 settles: utterance 1 was invalidated by coverage and
        // must STILL be rejected for both deny and allow.
        gate.updatePresentation(visible, now: t0.addingTimeInterval(4.0))
        #expect(gate.consumeApprovalDecision(.deny, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(4.1)) == nil)
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(7.0)) == nil)

        // Fresh presentation reset the reading delay at t0 + 4.0: fresh utterance 2 before 2s
        // cannot allow, and fresh utterance 3 after 2s succeeds.
        gate.noteSpeechStarted(utteranceID: 2, now: t0.addingTimeInterval(4.5))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(5.5)) == nil)
        gate.noteSpeechStarted(utteranceID: 3, now: t0.addingTimeInterval(6.2))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 3, now: t0.addingTimeInterval(6.5)) == "req-cover")
    }

    @Test func emptySpeechOnsetDoesNotReEnableDelegationOfConsumedAnswerAndExcludesConsumedFragments() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = LiveSpeechTurnTracker()

        // 1. User says "yes" to approve a card; output flushes it and consumes the turn.
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("u1")]),
            isOverBot: false, now: t0, onPersonTurn: { _, _, _ in false }
        )
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("u1"), "delta": .string("yes")]),
            isOverBot: false, now: t0.addingTimeInterval(0.2), onPersonTurn: { _, _, _ in false }
        )
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Approved.")]),
            isOverBot: false, now: t0.addingTimeInterval(0.5),
            onPersonTurn: { _, spoken, _ in spoken == "yes" }
        )
        #expect(tracker.delegationPrompt(now: t0.addingTimeInterval(0.6)) == nil)

        // 2. Intervening empty speech_started (no words) followed by a delayed delegation.created:
        // must NOT re-enable delegation of the consumed "yes".
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("u2_empty")]),
            isOverBot: false, now: t0.addingTimeInterval(1.0), onPersonTurn: { _, _, _ in false }
        )
        let delayedDelegate = tracker.ingest(
            rawEvent: .object([
                "type": .string("delegation.created"),
                "item": .object(["id": .string("del_stale"), "type": .string("delegation"), "target": .string("client")]),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(1.2), onPersonTurn: { _, _, _ in false }
        )
        #expect(delayedDelegate.isEmpty)
        #expect(tracker.delegationPrompt(now: t0.addingTimeInterval(1.2)) == nil)

        // 3. A later fresh prompt delegates cleanly and its context excludes the consumed "yes".
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("u3")]),
            isOverBot: false, now: t0.addingTimeInterval(2.0), onPersonTurn: { _, _, _ in false }
        )
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("u3"), "delta": .string("Check disk space")]),
            isOverBot: false, now: t0.addingTimeInterval(2.2), onPersonTurn: { _, _, _ in false }
        )
        let freshDelegate = tracker.ingest(
            rawEvent: .object([
                "type": .string("delegation.created"),
                "item": .object(["id": .string("del_fresh"), "type": .string("delegation"), "target": .string("client")]),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(2.5), onPersonTurn: { _, _, _ in false }
        )
        #expect(freshDelegate == [.delegate(id: "del_fresh")])
        let built = tracker.delegationPrompt(now: t0.addingTimeInterval(2.5))
        #expect(built?.prompt == "Check disk space")
        #expect(built?.context.contains("yes") == false)
    }

    @Test func redirectGuardDropsCancelledAndLateResultsBeforeGenerationAndWithNewTypedTurn() {
        let pending = LiveRedirectGuard.Pending(
            turnID: "live-ask-1",
            runtime: "rt-1",
            delegationID: "del-1",
            isDelegatedVoice: true
        )

        // 1. Cancelled BEFORE correctionGeneration resolves -> CancellationError maps to
        // SteerOutcome.nextMessage, but LiveRedirectGuard MUST drop it (never enqueue/drain).
        let cancelOutcome = SteerOutcome.redirect(result: nil, error: CancellationError())
        #expect(cancelOutcome == .nextMessage)
        let beforeGen = LiveRedirectGuard.resolve(
            outcome: cancelOutcome,
            wasCancelled: true,
            pending: pending,
            currentLiveTurnID: nil,
            currentLiveIsFinished: true,
            currentRuntime: "rt-1",
            activeDelegationID: nil,
            isStopping: false,
            hasRunningTool: false
        )
        #expect(beforeGen == .drop)

        // 2. Cancelled AFTER sending RPC, late .redirected arrives while a NEW typed turn is live ->
        // MUST drop (never call changeCourse on the typed turn).
        let lateAfterCancel = LiveRedirectGuard.resolve(
            outcome: .redirected,
            wasCancelled: true,
            pending: pending,
            currentLiveTurnID: "live-typed-2",
            currentLiveIsFinished: false,
            currentRuntime: "rt-1",
            activeDelegationID: nil,
            isStopping: false,
            hasRunningTool: false
        )
        #expect(lateAfterCancel == .drop)

        // 3. Even without explicit cancel flag, late .redirected after original turn ended and a
        // new typed turn started MUST drop (never mutate live-typed-2).
        let lateWithNewTyped = LiveRedirectGuard.resolve(
            outcome: .redirected,
            wasCancelled: false,
            pending: pending,
            currentLiveTurnID: "live-typed-2",
            currentLiveIsFinished: false,
            currentRuntime: "rt-1",
            activeDelegationID: "del-1",
            isStopping: false,
            hasRunningTool: false
        )
        #expect(lateWithNewTyped == .drop)

        // 4. Runtime changed or delegation superseded -> drop.
        #expect(LiveRedirectGuard.resolve(
            outcome: .redirected, wasCancelled: false, pending: pending,
            currentLiveTurnID: "live-ask-1", currentLiveIsFinished: false,
            currentRuntime: "rt-2", activeDelegationID: "del-1",
            isStopping: false, hasRunningTool: false
        ) == .drop)
        #expect(LiveRedirectGuard.resolve(
            outcome: .redirected, wasCancelled: false, pending: pending,
            currentLiveTurnID: "live-ask-1", currentLiveIsFinished: false,
            currentRuntime: "rt-1", activeDelegationID: "del-2",
            isStopping: false, hasRunningTool: false
        ) == .drop)

        // 5. Valid uncancelled redirect on the original live turn changes course (or steers when a
        // tool is running).
        #expect(LiveRedirectGuard.resolve(
            outcome: .redirected, wasCancelled: false, pending: pending,
            currentLiveTurnID: "live-ask-1", currentLiveIsFinished: false,
            currentRuntime: "rt-1", activeDelegationID: "del-1",
            isStopping: false, hasRunningTool: false
        ) == .changeCourse)
        #expect(LiveRedirectGuard.resolve(
            outcome: .redirected, wasCancelled: false, pending: pending,
            currentLiveTurnID: "live-ask-1", currentLiveIsFinished: false,
            currentRuntime: "rt-1", activeDelegationID: "del-1",
            isStopping: false, hasRunningTool: true
        ) == .addSteer(answerLost: false, targetTurnID: "live-ask-1"))
    }

    @Test func removingQueuedAskNeverLetsIdenticalTypedTurnInheritOwnershipOrFastSettle() {
        // Case A: remove from Up Next -> identical typed message streams -> cancel_hermes must NOT
        // claim or stop the typed turn.
        do {
            let actions = FakeActions()
            let queuedID = UUID()
            actions.snapshot = .init(liveTurnID: "live-existing", liveUserText: "Other work")
            actions.onSubmit = { _, _ in
                actions.snapshot.queuedIDs.insert(queuedID)
                return .queued(queuedID: queuedID)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-rem",
                                  arguments: .object(["request": .string("Check the NAS")]), actions: actions)
            #expect(bridge.ownedQueuedID == queuedID)

            // User removes the queued item from Up Next without promotion.
            actions.snapshot.queuedIDs.remove(queuedID)
            actions.snapshot.withdrawnQueuedIDs.insert(queuedID)
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            let settledOnRemove = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!settledOnRemove)
            #expect(!bridge.isConsultActive)

            // User now types an identical message -> must NOT be claimed or stopped by cancel_hermes.
            actions.snapshot.liveTurnID = "live-typed-identical"
            actions.snapshot.liveUserText = "Check the NAS"
            let settledOnTyped = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!settledOnTyped)
            #expect(bridge.ownedTurnID == nil)

            bridge.handleToolCall(name: "cancel_hermes", callID: "can-rem", arguments: nil, actions: actions)
            #expect(actions.stopped.isEmpty)
        }

        // Case B: remove from Up Next -> identical typed message fast-settles -> bridge must NOT
        // claim or speak its reply.
        do {
            let actions = FakeActions()
            let queuedID = UUID()
            actions.snapshot = .init(liveTurnID: "live-existing", liveUserText: "Other work")
            actions.onSubmit = { _, _ in
                actions.snapshot.queuedIDs.insert(queuedID)
                return .queued(queuedID: queuedID)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-rem-fast",
                                  arguments: .object(["request": .string("Check the NAS")]), actions: actions)

            // Removed from Up Next AND an identical typed turn already fast-settled in the same snapshot.
            actions.snapshot.queuedIDs.remove(queuedID)
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "typed-fast-1", userText: "Check the NAS", answer: "Typed reply"))
            let settledFast = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!settledFast)
            #expect(actions.spoken.isEmpty)
            #expect(!bridge.isConsultActive)
        }

        // Case C: explicitly promoted queued item that fast-settles before sync (`promotedQueuedTurns`)
        // DOES settle cleanly by exact UUID -> turnID mapping.
        do {
            let actions = FakeActions()
            let queuedID = UUID()
            actions.snapshot = .init(liveTurnID: "live-existing", liveUserText: "Other work")
            actions.onSubmit = { _, _ in
                actions.snapshot.queuedIDs.insert(queuedID)
                return .queued(queuedID: queuedID)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-prom-fast",
                                  arguments: .object(["request": .string("Check the NAS")]), actions: actions)
            actions.snapshot.queuedIDs.remove(queuedID)
            actions.snapshot.liveTurnID = nil
            actions.snapshot.promotedQueuedTurns[queuedID] = "turn-promoted-fast"
            actions.snapshot.settledTurns.append(.init(id: "turn-promoted-fast", userText: "Check the NAS", answer: "NAS is healthy."))
            let settledPromoted = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(settledPromoted)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "NAS is healthy.")
            #expect(actions.spoken[0].1 == "del-prom-fast")
        }
    }

    @Test func repeatedItemOnsetAndBareReplayAfterSettlementCannotApproveNextCard() {
        let t0 = Date(timeIntervalSince1970: 9_000)

        // (a) Item A onset + untimed "yes" delta -> card replaced with eligible B before flush ->
        // repeated speech_started + delta for A MUST NOT mint a new UID or approve B.
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var approved: [String] = []

            gate.updatePresentation(.init(requestID: "req-A", isFlagged: false, visibleCommand: "df -h",
                                          commandOverflows: false, isForegroundVisible: true), now: t0)
            let startA = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_A")]),
                isOverBot: false, now: t0.addingTimeInterval(3), onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uidA) = startA.first {
                gate.noteSpeechStarted(utteranceID: uidA, now: t0.addingTimeInterval(3))
            }
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("item_A"), "delta": .string("yes")]),
                isOverBot: false, now: t0.addingTimeInterval(3.1), onPersonTurn: { _, _, _ in false }
            )

            // Replace card A with fully eligible card B before output or delegation flushes A.
            gate.updatePresentation(.init(requestID: "req-B", isFlagged: false, visibleCommand: "rm -rf /tmp/x",
                                          commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(3.5))

            // Repeat speech_started and delta for item_A after B's reading delay elapsed.
            let repeatStartA = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_A")]),
                isOverBot: false, now: t0.addingTimeInterval(6.0), onPersonTurn: { _, _, _ in false }
            )
            #expect(repeatStartA.isEmpty)
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("item_A"), "delta": .string("yes")]),
                isOverBot: false, now: t0.addingTimeInterval(6.1), onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Okay.")]),
                isOverBot: false, now: t0.addingTimeInterval(6.2)
            ) { uid, _, _ in
                if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(6.2)) {
                    approved.append(id)
                    return true
                }
                return false
            }
            #expect(approved.isEmpty)

            // A retired item_A replayed even later also emits no onset and cannot approve B.
            let lateRepeatA = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_A")]),
                isOverBot: false, now: t0.addingTimeInterval(7.0), onPersonTurn: { _, _, _ in false }
            )
            #expect(lateRepeatA.isEmpty)
        }

        // (b) Bare onset + bare delta after an ordinary settlement MUST fail closed, while a
        // genuinely new post-card correlated item_id onset still approves B.
        do {
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            var tracker = LiveSpeechTurnTracker()
            var approved: [String] = []

            // Turn 1: ordinary bare speech_started -> bare "yes" -> ordinary settlement.
            _ = tracker.ingest(rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]),
                               isOverBot: false, now: t0, onPersonTurn: { _, _, _ in false })
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.input_transcript.delta"), "delta": .string("yes")]),
                               isOverBot: false, now: t0.addingTimeInterval(0.2), onPersonTurn: { _, _, _ in false })
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Sure.")]),
                               isOverBot: false, now: t0.addingTimeInterval(0.4)) { _, _, _ in false }

            // Card B becomes fully eligible.
            gate.updatePresentation(.init(requestID: "req-B2", isFlagged: false, visibleCommand: "df -h",
                                          commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(1.0))

            // Bare onset + bare delta replay after ordinary settlement must fail closed.
            let bareReplay = tracker.ingest(rawEvent: .object(["type": .string("input_audio_buffer.speech_started")]),
                                            isOverBot: false, now: t0.addingTimeInterval(3.5), onPersonTurn: { _, _, _ in false })
            if case .speechStarted(let uid) = bareReplay.first {
                gate.noteSpeechStarted(utteranceID: uid, now: t0.addingTimeInterval(3.5))
            }
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.input_transcript.delta"), "delta": .string("yes")]),
                               isOverBot: false, now: t0.addingTimeInterval(3.6), onPersonTurn: { _, _, _ in false })
            _ = tracker.ingest(rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Done.")]),
                               isOverBot: false, now: t0.addingTimeInterval(3.7)) { uid, _, _ in
                #expect(uid == nil)
                if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(3.7)) {
                    approved.append(id)
                    return true
                }
                return false
            }
            #expect(approved.isEmpty)

            // Genuinely new post-card correlated item_id onset still succeeds.
            let freshStart = tracker.ingest(
                rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_B2")]),
                isOverBot: false, now: t0.addingTimeInterval(4.0), onPersonTurn: { _, _, _ in false }
            )
            if case .speechStarted(let uid) = freshStart.first {
                gate.noteSpeechStarted(utteranceID: uid, now: t0.addingTimeInterval(4.0))
            }
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.input_transcript.delta"), "item_id": .string("item_B2"), "delta": .string("yes")]),
                isOverBot: false, now: t0.addingTimeInterval(4.1), onPersonTurn: { _, _, _ in false }
            )
            _ = tracker.ingest(
                rawEvent: .object(["type": .string("session.output_transcript.delta"), "delta": .string("Running.")]),
                isOverBot: false, now: t0.addingTimeInterval(4.2)
            ) { uid, _, _ in
                if let uid, let id = gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: uid, now: t0.addingTimeInterval(4.2)) {
                    approved.append(id)
                    return true
                }
                return false
            }
            #expect(approved == ["req-B2"])
        }
    }

    @Test func earlyOnsetAllowRejectedEvenWhenFlushedLateWhileDenyRemainsImmediate() {
        let t0 = Date(timeIntervalSince1970: 9_500)
        var gate = LiveApprovalGate()
        gate.setCallActive(true)
        gate.updatePresentation(.init(requestID: "req-delay", isFlagged: false, visibleCommand: "df -h /volume1",
                                      commandOverflows: false, isForegroundVisible: true), now: t0)

        // Spoken "yes" starts at +0.3s and flushes late at +2.5s: MUST be rejected for Allow.
        gate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(0.3))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(2.5)) == nil)
        #expect(gate.lastAllowRejectedForReadingDelay)

        // Spoken "no" starting at +0.3s succeeds immediately (no reading delay for Deny).
        var denyGate = LiveApprovalGate()
        denyGate.setCallActive(true)
        denyGate.updatePresentation(.init(requestID: "req-deny", isFlagged: false, visibleCommand: "df -h /volume1",
                                          commandOverflows: false, isForegroundVisible: true), now: t0)
        denyGate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(0.3))
        #expect(denyGate.consumeApprovalDecision(.deny, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(0.4)) == "req-deny")

        // Fresh Allow starting AFTER the 2.0s reading delay succeeds.
        gate.noteSpeechStarted(utteranceID: 2, now: t0.addingTimeInterval(2.6))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(2.8)) == "req-delay")
    }

    @Test func approvalGateRequiresNonEmptyTransportIDAndUniquePresentationTokenForIdenticalCommands() {
        let missing = ApprovalRequest(requestID: nil, command: "df -h", description: "Check disk", choices: [.once, .deny])
        #expect(missing.transportRequestID == nil)

        var whitespace = ApprovalRequest(requestID: "   ", command: "df -h", description: "Check disk", choices: [.once, .deny])
        whitespace.gatewayRequestID = "\n\t"
        #expect(whitespace.transportRequestID == nil)

        let withRunID = ApprovalRequest(requestID: " req_1 ", command: "df -h", description: "Check disk", choices: [.once, .deny])
        #expect(withRunID.transportRequestID == "req_1")

        var withGatewayID = ApprovalRequest(requestID: nil, command: "df -h", description: "Check disk", choices: [.once, .deny])
        withGatewayID.gatewayRequestID = "rpc_7"
        #expect(withGatewayID.transportRequestID == "rpc_7")

        let t0 = Date(timeIntervalSince1970: 10_000)
        var gate = LiveApprovalGate()
        gate.setCallActive(true)

        // Empty/whitespace requestID fails closed in LiveApprovalGate.Presentation.
        gate.updatePresentation(.init(requestID: "   ", presentationToken: UUID(), isFlagged: false,
                                      visibleCommand: "df -h", commandOverflows: false, isForegroundVisible: true), now: t0)
        #expect(!gate.canSpeakApproval(id: "   "))

        // Replacement by an identical command (even with the same requestID, distinct presentationToken)
        // invalidates captured speech and restarts the reading delay.
        let token1 = UUID()
        let token2 = UUID()
        gate.updatePresentation(.init(requestID: "req_1", presentationToken: token1, isFlagged: false,
                                      visibleCommand: "df -h", commandOverflows: false, isForegroundVisible: true), now: t0)
        gate.noteSpeechStarted(utteranceID: 1, now: t0.addingTimeInterval(2.5))
        gate.updatePresentation(.init(requestID: "req_1", presentationToken: token2, isFlagged: false,
                                      visibleCommand: "df -h", commandOverflows: false, isForegroundVisible: true), now: t0.addingTimeInterval(2.6))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 1, now: t0.addingTimeInterval(5.0)) == nil)
        #expect(!gate.canAcceptAllow(id: "req_1", now: t0.addingTimeInterval(4.0)))
        gate.noteSpeechStarted(utteranceID: 2, now: t0.addingTimeInterval(4.8))
        #expect(gate.consumeApprovalDecision(.allow, source: .userSpeech, utteranceID: 2, now: t0.addingTimeInterval(5.0)) == "req_1")
    }

    @Test func queuedSteerFallbackRetainsAllOwnedQueuedIDsAndCancelWithdrawsBothWithoutTouchingUnrelatedWork() {
        let actions = FakeActions()
        let unrelatedQ = UUID()
        let askQ = UUID()
        let steerQ = UUID()
        actions.snapshot = .init(liveTurnID: "typed-running", liveUserText: "User typed turn", queuedIDs: [unrelatedQ])
        var submitCount = 0
        actions.onSubmit = { _, _ in
            submitCount += 1
            let qid = submitCount == 1 ? askQ : steerQ
            actions.snapshot.queuedIDs.insert(qid)
            return .queued(queuedID: qid)
        }
        // Force steer fallback path instead of in-place update.
        actions.onUpdateQueued = { _, _, _ in false }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "call-ask-1",
                              arguments: .object(["request": .string("Check NAS")]), actions: actions)
        #expect(bridge.activeDelegationID == "call-ask-1")
        #expect(bridge.ownedQueuedIDs == [askQ])

        bridge.handleToolCall(name: "steer_hermes", callID: "call-steer-2",
                              arguments: .object(["message": .string("Only volume 2")]), actions: actions)
        #expect(bridge.activeDelegationID == "call-ask-1")
        #expect(bridge.ownedQueuedIDs == [askQ, steerQ])

        bridge.handleToolCall(name: "cancel_hermes", callID: "call-cancel-3", arguments: nil, actions: actions)
        #expect(Set(actions.withdrawn) == Set([askQ, steerQ]))
        #expect(actions.stopped.isEmpty)
        #expect(actions.snapshot.queuedIDs == [unrelatedQ])
        #expect(bridge.ownedQueuedIDs.isEmpty)
    }

    @Test func cancelReconcilesRefusedRedirectFallbackAndJustPromotedAskWithNoInterveningSync() {
        // (a) Refused redirect -> queuedFallback recorded while original turn is still live ->
        // cancel_hermes with NO intervening sync/stream event withdraws fallback AND stops original
        // turn while preserving unrelated queue entries.
        do {
            let actions = FakeActions()
            let unrelatedQ = UUID()
            let fallbackQ = UUID()
            let redirectToken = UUID()
            actions.snapshot = .init(queuedIDs: [unrelatedQ])
            actions.onSubmit = { _, _ in
                actions.snapshot.liveTurnID = "live-ask"
                actions.snapshot.liveUserText = "Check NAS"
                return .started(turnID: "live-ask")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-refusal",
                                  arguments: .object(["request": .string("Check NAS")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "del-steer",
                                  arguments: .object(["message": .string("Focus on volume 2")]), actions: actions)

            // Redirect fails asynchronously and records queuedFallback while live-ask is still running.
            // Crucially, NO bridge.sync(...) runs before cancel_hermes.
            actions.snapshot.queuedIDs.insert(fallbackQ)
            actions.snapshot.redirectResolutions[redirectToken] = .queuedFallback(queuedID: fallbackQ)

            bridge.handleToolCall(name: "cancel_hermes", callID: "del-cancel", arguments: nil, actions: actions)
            #expect(actions.withdrawn == [fallbackQ])
            #expect(actions.stopped == ["live-ask"])
            #expect(actions.snapshot.queuedIDs == [unrelatedQ])
        }

        // (b) Queued ask promoted into liveTurnID just before cancel_hermes with NO intervening sync:
        // cancel_hermes reconciles the promotion and stops the newly promoted running turn.
        do {
            let actions = FakeActions()
            let askQ = UUID()
            actions.snapshot = .init(liveTurnID: "typed-1", liveUserText: "Unrelated typed turn")
            actions.onSubmit = { _, _ in
                actions.snapshot.queuedIDs.insert(askQ)
                return .queued(queuedID: askQ)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-prom-cancel",
                                  arguments: .object(["request": .string("Check NAS")]), actions: actions)

            // Unrelated turn finishes and ConversationModel promotes askQ immediately before cancel.
            actions.snapshot.queuedIDs.remove(askQ)
            actions.snapshot.liveTurnID = "live-promoted"
            actions.snapshot.liveUserText = "Check NAS"
            actions.snapshot.promotedFromQueuedID = askQ
            actions.snapshot.promotedQueuedTurns[askQ] = "live-promoted"

            bridge.handleToolCall(name: "cancel_hermes", callID: "del-cancel-2", arguments: nil, actions: actions)
            #expect(actions.stopped == ["live-promoted"])
            #expect(actions.withdrawn.isEmpty)
        }
    }

    @Test func redirectDispatcherSendsZeroFramesWhenCancelledDuringSuspendedSocketAcquisition() async {
        actor Harness {
            var socketContinuation: CheckedContinuation<String, any Error>?
            var sendCount = 0
            var generationCount = 0
            var currentLiveTurnID: String? = "live-ask-1"
            var activeDelegationID: String? = "del-1"

            func waitForSocket() async throws -> String {
                try await withCheckedThrowingContinuation { cont in
                    socketContinuation = cont
                }
            }
            func hasWaiter() -> Bool { socketContinuation != nil }
            func cancelAndReplaceTurn() {
                activeDelegationID = nil
                currentLiveTurnID = "typed-turn-2"
            }
            func resumeSocket() {
                socketContinuation?.resume(returning: "mock-socket")
                socketContinuation = nil
            }
            func noteGeneration() -> Int {
                generationCount += 1
                return 7
            }
            func noteSend() { sendCount += 1 }
            func state() -> (turnID: String?, delegationID: String?) { (currentLiveTurnID, activeDelegationID) }
        }

        // Test BOTH legacy (sessionAuthority == false) and session-authority (true) gateways.
        for authority in [false, true] {
            let harness = Harness()
            let pending = LiveRedirectGuard.Pending(
                turnID: "live-ask-1", runtime: "rt-1", delegationID: "del-1", isDelegatedVoice: true
            )
            // Mirror MainActor synchronous `validateBeforeSend` with a Sendable lock-free snapshot.
            final class Box: @unchecked Sendable {
                var currentLiveTurnID: String? = "live-ask-1"
                var activeDelegationID: String? = "del-1"
            }
            let box = Box()

            let dispatchTask = Task {
                try await LiveRedirectDispatcher.dispatch(
                    acquireSocket: { try await harness.waitForSocket() },
                    sessionAuthority: { _ in authority },
                    generation: { await harness.noteGeneration() },
                    validateBeforeSend: {
                        LiveRedirectGuard.canDispatch(
                            wasCancelled: Task.isCancelled,
                            pending: pending,
                            currentLiveTurnID: box.currentLiveTurnID,
                            currentLiveIsFinished: false,
                            currentRuntime: "rt-1",
                            activeDelegationID: box.activeDelegationID,
                            isStopping: false
                        )
                    },
                    buildParams: { gen, auth in
                        try SessionWire.correction(
                            sessionID: "rt-1", text: "Actually volume 2", profile: nil,
                            generation: gen, sessionAuthority: auth
                        )
                    },
                    send: { _, _ in
                        await harness.noteSend()
                        return .object(["ok": .bool(true)])
                    }
                )
            }

            while await !harness.hasWaiter() {
                await Task.yield()
            }
            // Cancel the delegation AND start a new typed turn before the socket wakes up.
            box.activeDelegationID = nil
            box.currentLiveTurnID = "typed-turn-2"
            await harness.cancelAndReplaceTurn()
            dispatchTask.cancel()
            await harness.resumeSocket()

            do {
                _ = try await dispatchTask.value
                Issue.record("Cancelled redirect after suspended socket acquisition must throw")
            } catch is CancellationError {
                // Expected.
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
            let sends = await harness.sendCount
            let gens = await harness.generationCount
            #expect(sends == 0)
            #expect(gens == 0)
        }
    }

    @Test func realtimeLoopbackIsolatesNonMockBackendWithZeroSessionPosts() async throws {
        let nonMockURL = URL(string: "https://hermes.example.com")!
        let localMockURL = URL(string: "http://127.0.0.1:19119")!

        // Default HERMES_REALTIME_LOOPBACK: isolated local only, zero backend POSTs for ANY host.
        #expect(VoiceLiveLoopbackPolicy.resolve(loopbackEnabled: true, mockHandshakeEnabled: false, backendURL: nonMockURL) == .isolatedLocalOnly)
        #expect(VoiceLiveLoopbackPolicy.resolve(loopbackEnabled: true, mockHandshakeEnabled: false, backendURL: localMockURL) == .isolatedLocalOnly)
        // Explicit mock handshake against a non-local backend is refused.
        #expect(VoiceLiveLoopbackPolicy.resolve(loopbackEnabled: true, mockHandshakeEnabled: true, backendURL: nonMockURL) == .refusedNonMockHost)
        // Explicit mock handshake against localhost is allowed.
        #expect(VoiceLiveLoopbackPolicy.resolve(loopbackEnabled: true, mockHandshakeEnabled: true, backendURL: localMockURL) == .mockHandshakeThenLocal)
        // Disabled loopback uses normal backend handshake.
        #expect(VoiceLiveLoopbackPolicy.resolve(loopbackEnabled: false, mockHandshakeEnabled: false, backendURL: nonMockURL) == nil)

        // End-to-end with a live local server: default loopback sends ZERO POSTs, and explicit
        // mock handshake propagates HTTP 502 rejections instead of swallowing them.
        final class Counter: @unchecked Sendable { var posts = 0 }
        let counter = Counter()
        let server = try await LoopbackServer.start { line, _ in
            if line.hasPrefix("POST /api/audio/voice-live/session") {
                counter.posts += 1
                return .page(502, "application/json", Data(#"{"detail":{"kind":"api_key_rejected","message":"OpenAI rejected OPENAI_API_KEY.","key":"OPENAI_API_KEY"}}"#.utf8))
            }
            return .page(404, "application/json", Data("{}".utf8))
        }
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("test-session"))

        // Default loopback does not call voiceLiveSession at all.
        if case .mockHandshakeThenLocal = VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: true, mockHandshakeEnabled: false, backendURL: client.baseURL
        ) {
            _ = try await client.voiceLiveSession(VoiceLiveRequest(engine: .gptLive, sdp: "v=0"), profile: nil)
        }
        #expect(counter.posts == 0)

        // Explicit mock handshake against a non-mock host is refused with zero POSTs.
        #expect(VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: true, mockHandshakeEnabled: true, backendURL: nonMockURL
        ) == .refusedNonMockHost)
        #expect(counter.posts == 0)

        // Explicit mock handshake against localhost propagates 502 api_key_rejected (never swallowed).
        #expect(VoiceLiveLoopbackPolicy.resolve(
            loopbackEnabled: true, mockHandshakeEnabled: true, backendURL: client.baseURL
        ) == .mockHandshakeThenLocal)
        do {
            _ = try await client.voiceLiveSession(VoiceLiveRequest(engine: .gptLive, sdp: "v=0"), profile: nil)
            Issue.record("Mock handshake must propagate 502 rejections rather than swallowing them")
        } catch let error as VoiceLiveError {
            #expect(error == .apiKeyRejected(message: "OpenAI rejected OPENAI_API_KEY.", key: "OPENAI_API_KEY"))
        }
        #expect(counter.posts == 1)
    }

    @Test func twoConcurrentRedirectRefusalsWithdrawBothFallbacksWithAndWithoutSync() {
        for syncBetweenRefusals in [false, true] {
            let actions = FakeActions()
            let unrelatedQ = UUID()
            let fallback1 = UUID()
            let fallback2 = UUID()
            let token1 = UUID()
            let token2 = UUID()
            var redirectCount = 0
            actions.snapshot = .init(queuedIDs: [unrelatedQ])
            actions.onSubmit = { _, _ in
                actions.snapshot.liveTurnID = "live-ask"
                actions.snapshot.liveUserText = "Check NAS"
                return .started(turnID: "live-ask")
            }
            actions.onRedirect = { _, _, _ in
                redirectCount += 1
                return .redirected(token: redirectCount == 1 ? token1 : token2, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-multi",
                                  arguments: .object(["request": .string("Check NAS")]), actions: actions)
            // Two concurrent steers on the same live turn before either redirect returns.
            bridge.handleToolCall(name: "steer_hermes", callID: "steer-1",
                                  arguments: .object(["message": .string("Check volume 2")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "steer-2",
                                  arguments: .object(["message": .string("And include snapshots")]), actions: actions)
            #expect(actions.redirected.count == 2)

            // First redirect fails with nextMessage -> fallback1.
            actions.snapshot.queuedIDs.insert(fallback1)
            actions.snapshot.redirectResolutions[token1] = .queuedFallback(queuedID: fallback1)
            if syncBetweenRefusals {
                let settled = bridge.sync(snapshot: actions.snapshot, actions: actions)
                #expect(!settled)
            }

            // Second redirect fails with nextMessage -> fallback2 (keyed by its own token).
            actions.snapshot.queuedIDs.insert(fallback2)
            actions.snapshot.redirectResolutions[token2] = .queuedFallback(queuedID: fallback2)

            // Immediate cancel withdraws BOTH owned fallbacks, stops live-ask, and preserves unrelatedQ.
            bridge.handleToolCall(name: "cancel_hermes", callID: "cancel-both", arguments: nil, actions: actions)
            #expect(Set(actions.withdrawn) == Set([fallback1, fallback2]))
            #expect(actions.stopped == ["live-ask"])
            #expect(actions.snapshot.queuedIDs == [unrelatedQ])
            #expect(bridge.ownedQueuedIDs.isEmpty)
            #expect(!bridge.isConsultActive)
        }
    }

    @Test func mixedTypedAndSpokenRedirectRefusalsPreserveTypedFallbackInBothOrdersAndSyncModes() {
        for typedArrivesFirst in [true, false] {
            for syncBetween in [false, true] {
                let actions = FakeActions()
                let unrelatedQ = UUID()
                let typedFallbackQ = UUID()
                let spokenFallbackQ = UUID()
                let spokenToken = UUID()
                let unrelatedToken = UUID()

                actions.snapshot = .init(queuedIDs: [unrelatedQ])
                actions.onSubmit = { _, _ in
                    actions.snapshot.liveTurnID = "live-mixed"
                    actions.snapshot.liveUserText = "Check NAS"
                    return .started(turnID: "live-mixed")
                }
                actions.onRedirect = { _, _, _ in
                    .redirected(token: spokenToken, successorID: nil)
                }

                var bridge = LiveDelegationBridge()
                bridge.handleToolCall(name: "ask_hermes", callID: "del-mixed",
                                      arguments: .object(["request": .string("Check NAS")]), actions: actions)
                bridge.handleToolCall(name: "steer_hermes", callID: "steer-spoken",
                                      arguments: .object(["message": .string("Spoken correction")]), actions: actions)

                let activeVoice = VoiceTurn(isVoiceTurn: true, context: "User: Check NAS", aside: .live)
                let typedFallbackVoice = LiveRedirectGuard.fallbackVoice(
                    isDelegatedVoice: false,
                    existingVoice: activeVoice,
                    aside: nil
                )
                let spokenFallbackVoice = LiveRedirectGuard.fallbackVoice(
                    isDelegatedVoice: true,
                    existingVoice: activeVoice,
                    aside: .live
                )
                #expect(typedFallbackVoice == nil)
                let typedSubmitParams = typedFallbackVoice?.submitParams ?? [:]
                #expect(typedSubmitParams.isEmpty)
                #expect(spokenFallbackVoice?.aside == .live)
                #expect(spokenFallbackVoice?.context == "User: Check NAS")

                // Typed sendFollowUp(.redirect) also runs on "live-mixed": it has no voice token and
                // never publishes into redirectResolutions (and even an unrelated token must never
                // spend the spoken token).
                let deliverTypedRefusal = {
                    actions.snapshot.queuedIDs.insert(typedFallbackQ)
                    actions.snapshot.redirectResolutions[unrelatedToken] = .queuedFallback(queuedID: typedFallbackQ)
                }
                let deliverSpokenRefusal = {
                    actions.snapshot.queuedIDs.insert(spokenFallbackQ)
                    actions.snapshot.redirectResolutions[spokenToken] = .queuedFallback(queuedID: spokenFallbackQ)
                }

                if typedArrivesFirst {
                    deliverTypedRefusal()
                    if syncBetween {
                        let finished = bridge.sync(snapshot: actions.snapshot, actions: actions)
                        #expect(!finished)
                    }
                    deliverSpokenRefusal()
                } else {
                    deliverSpokenRefusal()
                    if syncBetween {
                        let finished = bridge.sync(snapshot: actions.snapshot, actions: actions)
                        #expect(!finished)
                    }
                    deliverTypedRefusal()
                }

                bridge.handleToolCall(name: "cancel_hermes", callID: "cancel-mixed", arguments: nil, actions: actions)
                #expect(actions.withdrawn == [spokenFallbackQ])
                #expect(actions.stopped == ["live-mixed"])
                #expect(actions.snapshot.queuedIDs == Set([unrelatedQ, typedFallbackQ]))
                #expect(bridge.ownedQueuedIDs.isEmpty)
                #expect(!bridge.isConsultActive)

                // Even after the live call ends, a typed fallback still carries zero voice extras.
                actions.isVoiceAlive = false
                let afterCallTypedVoice = LiveRedirectGuard.fallbackVoice(
                    isDelegatedVoice: false,
                    existingVoice: activeVoice,
                    aside: nil
                )
                #expect(afterCallTypedVoice == nil)
                let afterCallTypedParams = afterCallTypedVoice?.submitParams ?? [:]
                #expect(afterCallTypedParams.isEmpty)
            }
        }
    }

    @Test func normalSettlementBeforeDelayedSpokenRedirectRefusalHandlesCancelFallbackAndDropped() {
        // (a) Cancel during the gap between normal settlement and delayed refusal:
        // pending redirect is cancelled and late refusal resolves to .drop (never enqueues/drains).
        do {
            let actions = FakeActions()
            let redirectToken = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-gap-cancel"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-gap-cancel")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-gap-cancel",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-gap-cancel",
                                  arguments: .object(["message": .string("Check volume 2 instead")]), actions: actions)

            // Original turn settles NORMALLY (wasInterrupted: false) while redirect is still pending.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-gap-cancel", userText: "Check disk",
                                                       answer: "Volume 1 has 2 TB free.", wasInterrupted: false))
            let gapCancelFinished = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!gapCancelFinished)
            #expect(bridge.isConsultActive)
            #expect(bridge.activeDelegationID == "del-gap-cancel")
            #expect(actions.spoken.isEmpty)

            // Cancel during the gap cancels the pending redirect and ends the consult cleanly.
            bridge.handleToolCall(name: "cancel_hermes", callID: "cn-gap-cancel", arguments: nil, actions: actions)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)
            #expect(actions.cancelledRedirects.contains { $0.0 == "live-gap-cancel" && $0.1 == "del-gap-cancel" })

            // Delayed refusal arrives after cancel -> LiveRedirectGuard drops it (never enqueues/drains).
            let pending = LiveRedirectGuard.Pending(id: redirectToken, turnID: "live-gap-cancel",
                                                    runtime: "rt-1", delegationID: "del-gap-cancel",
                                                    isDelegatedVoice: true)
            #expect(LiveRedirectGuard.resolve(
                outcome: .nextMessage, wasCancelled: true, pending: pending,
                currentLiveTurnID: nil, currentLiveIsFinished: true, currentRuntime: "rt-1",
                activeDelegationID: nil, isStopping: false, hasRunningTool: false
            ) == .drop)
            #expect(LiveRedirectGuard.resolve(
                outcome: .nextMessage, wasCancelled: false, pending: pending,
                currentLiveTurnID: nil, currentLiveIsFinished: true, currentRuntime: "rt-1",
                activeDelegationID: nil, isStopping: false, hasRunningTool: false
            ) == .drop)
        }

        // (b) Without Cancel: bridge stays active across normal settlement, claims the delayed
        // .queuedFallback, tracks its promotion to a live turn, and completes only when it finishes.
        do {
            let actions = FakeActions()
            let redirectToken = UUID()
            let fallbackQ = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-gap-follow"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-gap-follow")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-gap-follow",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-gap-follow",
                                  arguments: .object(["message": .string("Check volume 2 instead")]), actions: actions)

            // Normal settlement BEFORE redirect RPC returns: bridge retains ownership and waits.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-gap-follow", userText: "Check disk",
                                                       answer: "Volume 1 has 2 TB free.", wasInterrupted: false))
            let gapFollowWait = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!gapFollowWait)
            #expect(bridge.isConsultActive)
            #expect(bridge.activeDelegationID == "del-gap-follow")
            #expect(actions.spoken.isEmpty)

            // Delayed refusal passes LiveRedirectGuard (activeDelegationID still matches), enqueues
            // fallbackQ, and drains it into "live-fallback-2".
            let pending = LiveRedirectGuard.Pending(id: redirectToken, turnID: "live-gap-follow",
                                                    runtime: "rt-1", delegationID: "del-gap-follow",
                                                    isDelegatedVoice: true)
            #expect(LiveRedirectGuard.resolve(
                outcome: .nextMessage, wasCancelled: false, pending: pending,
                currentLiveTurnID: nil, currentLiveIsFinished: true, currentRuntime: "rt-1",
                activeDelegationID: "del-gap-follow", isStopping: false, hasRunningTool: false
            ) == .enqueueFallback)

            actions.snapshot.redirectResolutions[redirectToken] = .queuedFallback(queuedID: fallbackQ)
            actions.snapshot.liveTurnID = "live-fallback-2"
            actions.snapshot.liveUserText = "Check volume 2 instead"
            actions.snapshot.promotedFromQueuedID = fallbackQ
            actions.snapshot.promotedQueuedTurns[fallbackQ] = "live-fallback-2"

            let gapPromotedFinished = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!gapPromotedFinished)
            #expect(bridge.isConsultActive)
            #expect(bridge.ownedTurnID == "live-fallback-2")
            #expect(actions.spoken.isEmpty)

            // Only when the promoted fallback settles does the bridge speak and finish the consult.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-fallback-2", userText: "Check volume 2 instead",
                                                       answer: "Volume 2 has 4 TB free.", wasInterrupted: false))
            let gapFallbackFinished = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(gapFallbackFinished)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Volume 2 has 4 TB free.")
            #expect(actions.spoken[0].1 == "del-gap-follow")
        }

        // (c) Delayed redirect resolves .dropped after normal settlement: bridge unblocks and
        // completes cleanly with the original settled reply (never hangs).
        do {
            let actions = FakeActions()
            let redirectToken = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-gap-drop"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-gap-drop")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-gap-drop",
                                  arguments: .object(["request": .string("Check backup")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-gap-drop",
                                  arguments: .object(["message": .string("Include logs")]), actions: actions)

            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-gap-drop", userText: "Check backup",
                                                       answer: "Backup is healthy.", wasInterrupted: false))
            let gapDropWait = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!gapDropWait)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            actions.snapshot.redirectResolutions[redirectToken] = .dropped
            let gapDropFinished = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(gapDropFinished)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Backup is healthy.")
            #expect(actions.spoken[0].1 == "del-gap-drop")
        }
    }

    @Test func adjacentUserItemsWithoutOutputKeepStopPromptSeparateAndCancelWithoutRedirect() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        var tracker = LiveSpeechTurnTracker()
        let actions = FakeActions()
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = "live-backup"
            actions.snapshot.liveUserText = text
            return .started(turnID: "live-backup")
        }
        var bridge = LiveDelegationBridge()

        // Item 1: "Check the backup status" -> session.delegation.created ("del-1").
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_1")]),
            isOverBot: false, now: t0, onPersonTurn: { _, _, _ in false }
        )
        _ = tracker.ingest(
            rawEvent: .object([
                "type": .string("session.input_transcript.delta"),
                "item_id": .string("item_1"),
                "delta": .string("Check the backup status"),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(0.3), onPersonTurn: { _, _, _ in false }
        )
        let firstActions = tracker.ingest(
            rawEvent: .object([
                "type": .string("session.delegation.created"),
                "delegation": .object(["id": .string("del-1")]),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(0.5), onPersonTurn: { _, _, _ in false }
        )
        #expect(firstActions == [.delegate(id: "del-1")])
        let firstPrompt = tracker.delegationPrompt(now: t0.addingTimeInterval(0.5))
        #expect(firstPrompt?.prompt == "Check the backup status")
        bridge.handleToolCall(
            name: VoiceLiveDelegation.Tool.ask.rawValue,
            callID: "del-1",
            arguments: .object(["request": .string(firstPrompt?.prompt ?? "")]),
            actions: actions,
            now: t0.addingTimeInterval(0.5)
        )
        #expect(bridge.isConsultActive)
        #expect(bridge.ownedTurnID == "live-backup")

        // Item 2 with NO intervening output transcript: "stop" -> session.delegation.created ("del-2").
        _ = tracker.ingest(
            rawEvent: .object(["type": .string("input_audio_buffer.speech_started"), "item_id": .string("item_2")]),
            isOverBot: false, now: t0.addingTimeInterval(1.5), onPersonTurn: { _, _, _ in false }
        )
        _ = tracker.ingest(
            rawEvent: .object([
                "type": .string("session.input_transcript.delta"),
                "item_id": .string("item_2"),
                "delta": .string("stop"),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(1.7), onPersonTurn: { _, _, _ in false }
        )
        let secondActions = tracker.ingest(
            rawEvent: .object([
                "type": .string("session.delegation.created"),
                "delegation": .object(["id": .string("del-2")]),
            ]),
            isOverBot: false, now: t0.addingTimeInterval(1.9), onPersonTurn: { _, _, _ in false }
        )
        #expect(secondActions == [.delegate(id: "del-2")])
        let secondPrompt = tracker.delegationPrompt(now: t0.addingTimeInterval(1.9))
        #expect(secondPrompt?.prompt == "stop")
        #expect(secondPrompt?.context.contains("Check the backup status") == true)

        // Mirrors TalkSession.delegated stop routing: two-word stop cancels instead of steering.
        let prompt = secondPrompt?.prompt ?? ""
        #expect(TalkEars.isStopPhrase(prompt) && prompt.split(separator: " ").count <= 2)
        if TalkEars.isStopPhrase(prompt), prompt.split(separator: " ").count <= 2 {
            bridge.handleToolCall(
                name: VoiceLiveDelegation.Tool.cancel.rawValue,
                callID: "del-2",
                arguments: nil,
                actions: actions,
                now: t0.addingTimeInterval(1.9)
            )
        } else {
            bridge.handleToolCall(
                name: VoiceLiveDelegation.Tool.steer.rawValue,
                callID: "del-2",
                arguments: .object(["message": .string(prompt)]),
                actions: actions,
                now: t0.addingTimeInterval(1.9)
            )
        }
        #expect(actions.redirected.isEmpty)
        #expect(actions.stopped == ["live-backup"])
        #expect(!bridge.isConsultActive)
    }

    @Test func voiceCancelBeforeTypedRedirectDispatchPreservesTypedTextAndReconcilesUncertainDelivery() async {
        // Exercises the actual production stop policy (`LiveRedirectGuard.shouldCancel(..., voiceOnly: true)`
        // + `LiveRedirectDispatcher.dispatch` + `LiveRedirectGuard.resolve`): voice Cancel cancels
        // ONLY delegated voice redirects, never a concurrent typed Redirect.
        let activeVoice = VoiceTurn(isVoiceTurn: true, context: "User: Check backup", aside: .live)
        let spokenToken = UUID()
        let typedToken = UUID()
        let spokenPending = LiveRedirectGuard.Pending(
            id: spokenToken, turnID: "live-stop-policy", runtime: "rt-1",
            delegationID: "del-stop-policy", isDelegatedVoice: true
        )
        let typedPending = LiveRedirectGuard.Pending(
            id: typedToken, turnID: "live-stop-policy", runtime: "rt-1",
            delegationID: nil, isDelegatedVoice: false
        )

        var cancelledTokens: Set<UUID> = []
        var isStopping = false
        var queuePaused = false
        var activeDelegationID: String? = "del-stop-policy"
        var pendingList = [spokenPending, typedPending]
        var pausedQueue: [(text: String, voice: VoiceTurn?)] = []
        var typedSentFrames = 0
        var spokenSentFrames = 0

        // Production stopOwnedTurn policy: voiceOnly = true, sets isStopping + queuePaused.
        let runStopOwnedTurnPolicy: (String) -> Void = { turnID in
            let toCancel = pendingList.filter {
                LiveRedirectGuard.shouldCancel(pending: $0, forTurnID: turnID, delegationID: activeDelegationID, voiceOnly: true)
            }
            for item in toCancel { cancelledTokens.insert(item.id) }
            pendingList.removeAll { cancelledTokens.contains($0.id) }
            activeDelegationID = nil
            isStopping = true
            queuePaused = true
        }

        // Part (a): Voice Cancel fires while BOTH redirects are suspended awaiting socket acquisition.
        let actions = FakeActions()
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = "live-stop-policy"
            actions.snapshot.liveUserText = text
            return .started(turnID: "live-stop-policy")
        }
        actions.onRedirect = { _, _, _ in .redirected(token: spokenToken, successorID: nil) }
        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-stop-policy",
                              arguments: .object(["request": .string("Check backup")]), actions: actions)
        bridge.handleToolCall(name: "steer_hermes", callID: "st-stop-policy",
                              arguments: .object(["message": .string("Check volume 2")]), actions: actions)

        // Cancel fires before socket acquisition completes.
        bridge.handleToolCall(name: "cancel_hermes", callID: "cn-stop-policy", arguments: nil, actions: actions)
        #expect(actions.stopped == ["live-stop-policy"])
        runStopOwnedTurnPolicy("live-stop-policy")
        #expect(cancelledTokens.contains(spokenToken))
        #expect(!cancelledTokens.contains(typedToken))

        // Spoken redirect aborts before send and resolves to .drop.
        var spokenError: (any Error)?
        do {
            _ = try await LiveRedirectDispatcher.dispatch(
                acquireSocket: { "sock" },
                sessionAuthority: { _ in true },
                generation: { 1 },
                validateBeforeSend: {
                    LiveRedirectGuard.canDispatch(
                        wasCancelled: cancelledTokens.contains(spokenToken),
                        pending: spokenPending,
                        currentLiveTurnID: "live-stop-policy",
                        currentLiveIsFinished: false,
                        currentRuntime: "rt-1",
                        activeDelegationID: activeDelegationID,
                        isStopping: isStopping
                    )
                },
                buildParams: { _, _ in [:] },
                send: { _, _ in
                    spokenSentFrames += 1
                    return .object([:])
                }
            )
        } catch {
            spokenError = error
        }
        #expect(spokenSentFrames == 0)
        let spokenAction = LiveRedirectGuard.resolve(
            outcome: SteerOutcome.redirect(result: nil, error: spokenError),
            wasCancelled: cancelledTokens.contains(spokenToken),
            pending: spokenPending,
            currentLiveTurnID: "live-stop-policy",
            currentLiveIsFinished: false,
            currentRuntime: "rt-1",
            activeDelegationID: activeDelegationID,
            isStopping: isStopping,
            hasRunningTool: false
        )
        #expect(spokenAction == .drop)

        // Typed redirect also sends 0 frames (definitely unsent because isStopping == true), is NOT
        // cancelled by voice Cancel, resolves to .enqueueFallback, and preserves text in paused Up Next
        // with voice == nil.
        var typedError: (any Error)?
        do {
            _ = try await LiveRedirectDispatcher.dispatch(
                acquireSocket: { "sock" },
                sessionAuthority: { _ in true },
                generation: { 1 },
                validateBeforeSend: {
                    LiveRedirectGuard.canDispatch(
                        wasCancelled: cancelledTokens.contains(typedToken),
                        pending: typedPending,
                        currentLiveTurnID: "live-stop-policy",
                        currentLiveIsFinished: false,
                        currentRuntime: "rt-1",
                        activeDelegationID: activeDelegationID,
                        isStopping: isStopping
                    )
                },
                buildParams: { _, _ in [:] },
                send: { _, _ in
                    typedSentFrames += 1
                    return .object([:])
                }
            )
        } catch {
            typedError = error
        }
        #expect(typedSentFrames == 0)
        let typedAction = LiveRedirectGuard.resolve(
            outcome: SteerOutcome.redirect(result: nil, error: typedError),
            wasCancelled: cancelledTokens.contains(typedToken),
            pending: typedPending,
            currentLiveTurnID: "live-stop-policy",
            currentLiveIsFinished: false,
            currentRuntime: "rt-1",
            activeDelegationID: activeDelegationID,
            isStopping: isStopping,
            hasRunningTool: false
        )
        #expect(typedAction == .enqueueFallback)
        let fallbackVoice = LiveRedirectGuard.fallbackVoice(isDelegatedVoice: false, existingVoice: activeVoice, aside: nil)
        #expect(fallbackVoice == nil)
        pausedQueue.append((text: "Typed redirect note", voice: fallbackVoice))
        #expect(queuePaused)
        #expect(pausedQueue.count == 1)
        #expect(pausedQueue[0].text == "Typed redirect note")
        #expect(pausedQueue[0].voice == nil)

        // Part (b): Typed redirect ALREADY went on the wire before voice Cancel, and its answer was
        // lost (.unknown) while turn A is stopping -> reconciles against A's captured identity
        // without replaying into Up Next or attaching to any later turn.
        let uncertainAction = LiveRedirectGuard.resolve(
            outcome: .unknown,
            wasCancelled: false,
            pending: typedPending,
            currentLiveTurnID: "live-stop-policy",
            currentLiveIsFinished: false,
            currentRuntime: "rt-1",
            activeDelegationID: nil,
            isStopping: true,
            hasRunningTool: false
        )
        #expect(uncertainAction == .reconcileSupersededTurn(capturedTurnID: "live-stop-policy", answerLost: true))
    }

    /// Cancelled redirects leave nothing behind once their tasks end, whether the cancel came before
    /// the frame went out or while Hermes was answering, and none of them acts afterwards.
    @MainActor
    @Test func cancelledRedirectsLeaveNoTokensOnceTheirTasksFinish() async {
        @MainActor final class Chat {
            var redirects = LiveRedirectTasks()
            var gates: [UUID: CheckedContinuation<Void, Never>] = [:]
            var sent: Set<UUID> = []
            var actions: [UUID: LiveRedirectGuard.Action] = [:]

            func wait(_ token: UUID) async {
                await withCheckedContinuation { gates[token] = $0 }
            }

            /// Mirrors `ConversationModel.redirect`, held at the socket or at Hermes's answer.
            func redirect(_ pending: LiveRedirectGuard.Pending, holdsAnswer: Bool) -> Task<Void, Never> {
                let task = Task {
                    defer { redirects.finish(pending.id) }
                    var result: JSONValue?
                    var failure: (any Error)?
                    do {
                        result = try await LiveRedirectDispatcher.dispatch(
                            acquireSocket: { if !holdsAnswer { await wait(pending.id) } },
                            sessionAuthority: { _ in false },
                            generation: { nil },
                            validateBeforeSend: { !Task.isCancelled },
                            buildParams: { _, _ in [:] },
                            send: { _, _ in
                                sent.insert(pending.id)
                                if holdsAnswer { await wait(pending.id) }
                                return .object(["status": .string("redirected")])
                            }
                        )
                    } catch {
                        failure = error
                    }
                    // The turn, runtime and delegation all still match, so only the cancel can drop it.
                    actions[pending.id] = LiveRedirectGuard.resolve(
                        outcome: SteerOutcome.redirect(result: result, error: failure),
                        wasCancelled: Task.isCancelled,
                        pending: pending,
                        currentLiveTurnID: pending.turnID,
                        currentLiveIsFinished: false,
                        currentRuntime: pending.runtime,
                        activeDelegationID: pending.delegationID,
                        isStopping: false,
                        hasRunningTool: false
                    )
                }
                redirects.track(task, for: pending)
                return task
            }
        }

        let chat = Chat()
        var tasks: [Task<Void, Never>] = []
        var spoken: Set<UUID> = []
        var answering: Set<UUID> = []
        for index in 0..<20 {
            let pending = LiveRedirectGuard.Pending(
                turnID: "live-long-chat", runtime: "rt-1", delegationID: "del-1", isDelegatedVoice: true
            )
            let holdsAnswer = index.isMultiple(of: 2)
            spoken.insert(pending.id)
            if holdsAnswer { answering.insert(pending.id) }
            tasks.append(chat.redirect(pending, holdsAnswer: holdsAnswer))
        }
        let typed = LiveRedirectGuard.Pending(turnID: "live-long-chat", runtime: "rt-1")
        tasks.append(chat.redirect(typed, holdsAnswer: false))
        while chat.gates.count < tasks.count { await Task.yield() }
        #expect(chat.redirects.tokens == spoken.union([typed.id]))
        #expect(chat.sent == answering)

        let cancelled = chat.redirects.cancel(forTurnID: "live-long-chat", delegationID: "del-1", voiceOnly: true)
        #expect(Set(cancelled.map(\.id)) == spoken)
        #expect(chat.redirects.tokens == [typed.id])

        for gate in chat.gates.values { gate.resume() }
        for task in tasks { await task.value }

        #expect(chat.redirects.tokens.isEmpty)
        #expect(spoken.allSatisfy { chat.actions[$0] == .drop })
        #expect(chat.actions[typed.id] == .changeCourse)
        // Those cancelled before their frame went out never sent it.
        #expect(chat.sent == answering.union([typed.id]))
    }

    /// A deferred redirect has no task yet, so dropping it must take it out of the turn's control:
    /// nothing else remembers that it was cancelled.
    @Test func droppedDeferredRedirectIsNeverHandedBackForDispatch() {
        var control = VoiceTurnControl()
        control.beginSubmit(turnID: "live-deferred", requiresGatewayReceipt: true)
        let dropped = UUID()
        let kept = UUID()
        for (token, delegationID) in [(dropped, "del-dropped"), (kept, "del-kept")] {
            #expect(control.requestRedirect(
                turnID: "live-deferred", token: token, text: "Check volume 2", aside: .live,
                delegationID: delegationID, currentLiveTurnID: "live-deferred", isRemoteTurn: false,
                promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
            ) == .deferUntilConfirmed)
        }
        #expect(control.cancelDeferredRedirects(forTurnID: nil, delegationID: "del-dropped") == [dropped])
        #expect(control.confirmSubmit(turnID: "live-deferred").deferredRedirects.map(\.token) == [kept])
    }

    @Test func lateTypedRedirectAfterTurnChangesNeverArmsOrReadsOnNewTurn() {
        let typedPending = LiveRedirectGuard.Pending(
            id: UUID(), turnID: "live-turn-A", runtime: "rt-1",
            delegationID: nil, isDelegatedVoice: false
        )

        // Test BOTH late success (.redirected) and uncertain delivery (.unknown) returning AFTER
        // turn A was voice-cancelled and a new turn B started on the same runtime.
        for outcome in [SteerOutcome.redirected, SteerOutcome.unknown] {
            let action = LiveRedirectGuard.resolve(
                outcome: outcome,
                wasCancelled: false,
                pending: typedPending,
                currentLiveTurnID: "live-turn-B",
                currentLiveIsFinished: false,
                currentRuntime: "rt-1",
                activeDelegationID: nil,
                isStopping: false,
                hasRunningTool: false
            )
            #expect(action == .reconcileSupersededTurn(capturedTurnID: "live-turn-A", answerLost: true))

            // Case 1: Turn A's stored transcript does NOT contain the redirect -> recorded missed
            // against A's captured turnID (never B's, never waiting).
            let missed = LiveRedirectGuard.reconcileSuperseded(
                text: "Actually check staging",
                capturedTurnID: "live-turn-A",
                currentLiveTurnID: "live-turn-B",
                storedSteersForCapturedTurn: [],
                storedUserMessagesAfterBaseline: []
            )
            #expect(missed == .recordMissed(turnID: "live-turn-A"))

            // Simulate turn B's follow-up attribution (toolFinished + textDelta on B):
            // A's missed record is neither waiting nor bound to B, so B NEVER arms or reads it,
            // while a real waiting steer on B IS armed and read.
            struct FollowUp { let id: String; let text: String; var isWaiting: Bool; let turnID: String? }
            var followUps = [
                FollowUp(id: "fu-A", text: "Actually check staging", isWaiting: false, turnID: "live-turn-A"),
                FollowUp(id: "fu-B", text: "Keep going on B", isWaiting: true, turnID: "live-turn-B"),
            ]
            // Even if a waiting record somehow carried A's turnID, B must still refuse it.
            followUps.append(FollowUp(id: "fu-A-wait", text: "Stale A wait", isWaiting: true, turnID: "live-turn-A"))

            // B's .toolFinished arms only waiting records bound to B.
            let armed = followUps.filter {
                LiveRedirectGuard.canAttributeSteer(isWaiting: $0.isWaiting, recordTurnID: $0.turnID, liveTurnID: "live-turn-B")
            }.map(\.id)
            #expect(armed == ["fu-B"])

            // B's .textDelta moves ONLY armed records bound to B into B's read steers.
            let readOnB = armed.compactMap { id in
                followUps.first {
                    $0.id == id && LiveRedirectGuard.canAttributeSteer(isWaiting: $0.isWaiting, recordTurnID: $0.turnID, liveTurnID: "live-turn-B")
                }?.text
            }
            #expect(readOnB == ["Keep going on B"])
            #expect(!readOnB.contains("Actually check staging"))

            // Case 2: Turn A's stored transcript ALREADY contains the redirect -> reconciled silently.
            let alreadyStored = LiveRedirectGuard.reconcileSuperseded(
                text: "Actually check staging",
                capturedTurnID: "live-turn-A",
                currentLiveTurnID: "live-turn-B",
                storedSteersForCapturedTurn: ["Actually check staging"],
                storedUserMessagesAfterBaseline: []
            )
            #expect(alreadyStored == .alreadyInTranscript)
        }
    }

    @Test func gatewayHeldRedirectBeforeAndAfterOriginalSettlementWaitsForSuccessorCompletion() {
        // (a) .heldByHermes arrives BEFORE original turn settles, even with REPEATED IDENTICAL
        // steer text ("Check disk" -> "Check disk") and predecessor persisted under a new stored
        // row id ("stored-orig") mapped through persistedTurnAliases: bridge must NOT complete on
        // the obsolete reply and must wait until takeExpectedFromGateway promotes the held token.
        do {
            let actions = FakeActions()
            let redirectToken = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-held-before"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-held-before")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-held-before",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-held-before",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)

            // Gateway answers `queued` (.heldByHermes) while "live-held-before" is still live.
            actions.snapshot.redirectResolutions[redirectToken] = .heldByHermes
            let whileLive = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!whileLive)
            #expect(bridge.isConsultActive)
            #expect(bridge.ownedTurnID == nil)
            #expect(actions.spoken.isEmpty)

            // Original turn settles normally and persists under a new stored row id ("stored-orig")
            // with the EXACT SAME user text ("Check disk") and row alias to "live-held-before".
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.persistedTurnAliases["stored-orig"] = "live-held-before"
            actions.snapshot.settledTurns.append(.init(id: "stored-orig", userText: "Check disk",
                                                       answer: "Obsolete volume 1 reply.", wasInterrupted: false))
            let onPredecessorSettle = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onPredecessorSettle)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            // Gateway promotes the held envelope through takeExpectedFromGateway.
            actions.snapshot.liveTurnID = "live-held-successor"
            actions.snapshot.liveUserText = "Check disk"
            actions.snapshot.promotedHeldTurns[redirectToken] = "live-held-successor"
            let onSuccessorStart = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onSuccessorStart)
            #expect(bridge.isConsultActive)
            #expect(bridge.ownedTurnID == "live-held-successor")

            // Held successor completes and persists under "stored-successor": bridge speaks its reply.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.persistedTurnAliases["stored-successor"] = "live-held-successor"
            actions.snapshot.settledTurns.append(.init(id: "stored-successor", userText: "Check disk",
                                                       answer: "Volume 2 has 4 TB free.", wasInterrupted: false))
            let onSuccessorDone = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(onSuccessorDone)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Volume 2 has 4 TB free.")
            #expect(actions.spoken[0].1 == "del-held-before")
        }

        // (b) .heldByHermes arrives AFTER original turn settled normally: bridge discards the
        // stashed obsolete reply and waits for the held successor to promote and complete.
        do {
            let actions = FakeActions()
            let redirectToken = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-held-after"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-held-after")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectToken, successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-held-after",
                                  arguments: .object(["request": .string("Check backup")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-held-after",
                                  arguments: .object(["message": .string("Check yesterday instead")]), actions: actions)

            // Original turn settles before redirect RPC returns.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-held-after", userText: "Check backup",
                                                       answer: "Today's backup is running.", wasInterrupted: false))
            let onOriginalSettle = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onOriginalSettle)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            // Delayed redirect resolves to .heldByHermes.
            actions.snapshot.redirectResolutions[redirectToken] = .heldByHermes
            let onHeldResolved = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onHeldResolved)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            // Held successor promotes and completes.
            actions.snapshot.liveTurnID = "live-held-after-2"
            actions.snapshot.liveUserText = "Check yesterday instead"
            actions.snapshot.promotedHeldTurns[redirectToken] = "live-held-after-2"
            let onSuccessorStart = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onSuccessorStart)
            #expect(bridge.ownedTurnID == "live-held-after-2")

            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-held-after-2", userText: "Check yesterday instead",
                                                       answer: "Yesterday's backup succeeded.", wasInterrupted: false))
            let onSuccessorDone = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(onSuccessorDone)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Yesterday's backup succeeded.")
            #expect(actions.spoken[0].1 == "del-held-after")
        }

        // (c) Two separately promoted held envelopes: promoting the first consumes ONLY the first
        // token, retaining the second envelope so settling the first does not end the consult early.
        do {
            let actions = FakeActions()
            let token1 = UUID()
            let token2 = UUID()
            var redirectTokens = [token1, token2]
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-two-env-0"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-two-env-0")
            }
            actions.onRedirect = { _, _, _ in
                .redirected(token: redirectTokens.removeFirst(), successorID: nil)
            }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-two-env",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-two-1",
                                  arguments: .object(["message": .string("Check volume 1")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-two-2",
                                  arguments: .object(["message": .string("Then check volume 2")]), actions: actions)

            actions.snapshot.redirectResolutions[token1] = .heldByHermes
            actions.snapshot.redirectResolutions[token2] = .heldByHermes
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(bridge.isConsultActive)

            // Envelope 1 promotes while envelope 2 remains held on the gateway.
            actions.snapshot.liveTurnID = "live-env-1"
            actions.snapshot.liveUserText = "Check volume 1"
            actions.snapshot.promotedHeldTurns[token1] = "live-env-1"
            let onEnv1Start = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onEnv1Start)
            #expect(bridge.ownedTurnID == "live-env-1")

            // Envelope 1 settles: must NOT complete early because token2 is still held.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-env-1", userText: "Check volume 1",
                                                       answer: "Volume 1 checked.", wasInterrupted: false))
            let onEnv1Settle = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onEnv1Settle)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            // Envelope 2 promotes and completes: consult now finishes with envelope 2's reply.
            actions.snapshot.liveTurnID = "live-env-2"
            actions.snapshot.liveUserText = "Then check volume 2"
            actions.snapshot.promotedHeldTurns[token2] = "live-env-2"
            let onEnv2Start = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onEnv2Start)
            #expect(bridge.ownedTurnID == "live-env-2")

            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-env-2", userText: "Then check volume 2",
                                                       answer: "Volume 2 has 4 TB free.", wasInterrupted: false))
            let onEnv2Done = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(onEnv2Done)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Volume 2 has 4 TB free.")
            #expect(actions.spoken[0].1 == "del-two-env")
        }
    }

    @Test func chatStopWithHeldRedirectClearsLegacyDispatcherAndPreservesAuthorityQueue() {
        // (a) Legacy dispatcher (`queueCleared: true`): Chat Stop purges the held entry back to
        // paused Up Next (`withdrawnHeldTokens`). Bridge must terminate the consult cleanly with
        // zero spoken partial reply so a fresh ask succeeds.
        do {
            let actions = FakeActions()
            let heldToken = UUID()
            var submits = 0
            actions.onSubmit = { text, _ in
                submits += 1
                let id = "live-legacy-stop-\(submits)"
                actions.snapshot.liveTurnID = id
                actions.snapshot.liveUserText = text
                return .started(turnID: id)
            }
            actions.onRedirect = { _, _, _ in .redirected(token: heldToken, successorID: nil) }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-leg-1",
                                  arguments: .object(["request": .string("Inspect logs")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-leg-1",
                                  arguments: .object(["message": .string("Inspect errors only")]), actions: actions)
            actions.snapshot.redirectResolutions[heldToken] = .heldByHermes
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(bridge.isConsultActive)

            // Predecessor stops and `giveBackClearedByStop` withdraws the held token.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-legacy-stop-1", userText: "Inspect logs",
                                                       answer: "Partial log scan…", wasInterrupted: true))
            actions.snapshot.withdrawnHeldTokens.insert(heldToken)
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!bridge.isConsultActive)
            #expect(bridge.activeDelegationID == nil)
            #expect(actions.spoken.isEmpty)

            // Fresh ask works immediately under its own delegation ID.
            bridge.handleToolCall(name: "ask_hermes", callID: "del-leg-2",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            #expect(bridge.isConsultActive)
            #expect(bridge.activeDelegationID == "del-leg-2")
            #expect(bridge.ownedTurnID == "live-legacy-stop-2")
        }

        // (b) Session authority (`queueCleared: false`): Stop interrupts only the predecessor;
        // `withdrawnHeldTokens` stays empty and the gateway-held turn still promotes and completes.
        do {
            let actions = FakeActions()
            let heldToken = UUID()
            actions.onSubmit = { text, _ in
                actions.snapshot.liveTurnID = "live-auth-orig"
                actions.snapshot.liveUserText = text
                return .started(turnID: "live-auth-orig")
            }
            actions.onRedirect = { _, _, _ in .redirected(token: heldToken, successorID: nil) }

            var bridge = LiveDelegationBridge()
            bridge.handleToolCall(name: "ask_hermes", callID: "del-auth-1",
                                  arguments: .object(["request": .string("Inspect logs")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "st-auth-1",
                                  arguments: .object(["message": .string("Inspect errors only")]), actions: actions)
            actions.snapshot.redirectResolutions[heldToken] = .heldByHermes
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)

            // Predecessor settles interrupted, but gateway kept its queue (`withdrawnHeldTokens` empty).
            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-auth-orig", userText: "Inspect logs",
                                                       answer: "Partial log scan…", wasInterrupted: true))
            let onPredecessorStopped = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!onPredecessorStopped)
            #expect(bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)

            // Gateway promotes the surviving held message next.
            actions.snapshot.liveTurnID = "live-auth-held"
            actions.snapshot.liveUserText = "Inspect errors only"
            actions.snapshot.promotedHeldTurns[heldToken] = "live-auth-held"
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(bridge.ownedTurnID == "live-auth-held")

            actions.snapshot.liveTurnID = nil
            actions.snapshot.liveUserText = nil
            actions.snapshot.settledTurns.append(.init(id: "live-auth-held", userText: "Inspect errors only",
                                                       answer: "Found two timeout errors.", wasInterrupted: false))
            let onHeldDone = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(onHeldDone)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.count == 1)
            #expect(actions.spoken[0].0 == "Found two timeout errors.")
            #expect(actions.spoken[0].1 == "del-auth-1")
        }
    }

    @Test func cancelAfterHeldSuccessorPromotesWithNoInterveningSyncStopsExactSuccessor() {
        let actions = FakeActions()
        let heldToken = UUID()
        actions.onSubmit = { text, _ in
            actions.snapshot.liveTurnID = "live-held-pre"
            actions.snapshot.liveUserText = text
            return .started(turnID: "live-held-pre")
        }
        actions.onRedirect = { _, _, _ in .redirected(token: heldToken, successorID: nil) }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-held-cancel",
                              arguments: .object(["request": .string("Check disk")]), actions: actions)
        bridge.handleToolCall(name: "steer_hermes", callID: "st-held-cancel",
                              arguments: .object(["message": .string("Check volume 2")]), actions: actions)
        actions.snapshot.redirectResolutions[heldToken] = .heldByHermes
        _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(bridge.ownedTurnID == nil)

        // Held successor promotes and starts running in `actions.snapshot`, and `cancel_hermes`
        // arrives BEFORE any intervening `sync`.
        actions.snapshot.liveTurnID = "live-held-promoted-now"
        actions.snapshot.liveUserText = "Check volume 2"
        actions.snapshot.promotedHeldTurns[heldToken] = "live-held-promoted-now"

        bridge.handleToolCall(name: "cancel_hermes", callID: "cancel-held-now", arguments: nil, actions: actions)
        #expect(actions.stopped == ["live-held-promoted-now"])
        #expect(!bridge.isConsultActive)
        #expect(bridge.ownedTurnID == nil)
    }

    @Test func directChatStopClearsActiveConsultWithoutPartialReplyAndAllowsFreshAsk() {
        let actions = FakeActions()
        var submitCount = 0
        actions.onSubmit = { text, _ in
            submitCount += 1
            let id = "live-chat-stop-\(submitCount)"
            actions.snapshot.liveTurnID = id
            actions.snapshot.liveUserText = text
            return .started(turnID: id)
        }

        var bridge = LiveDelegationBridge()
        bridge.handleToolCall(name: "ask_hermes", callID: "del-stop-1",
                              arguments: .object(["request": .string("Run full backup")]), actions: actions)
        #expect(bridge.isConsultActive)
        #expect(bridge.activeDelegationID == "del-stop-1")
        #expect(bridge.ownedTurnID == "live-chat-stop-1")

        // Person taps Chat Stop directly (no steer/redirect pending): turn settles interrupted.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.liveUserText = nil
        actions.snapshot.settledTurns.append(.init(id: "live-chat-stop-1", userText: "Run full backup",
                                                   answer: "Starting partial backup…", wasInterrupted: true))
        let handled = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(handled)
        #expect(!bridge.isConsultActive)
        #expect(bridge.activeDelegationID == nil)
        #expect(bridge.ownedTurnID == nil)
        #expect(actions.spoken.isEmpty)
        #expect(actions.notes.last?.0.contains("stopped") == true)

        // A fresh spoken ask starts cleanly with its own new delegation id (not routed as a steer).
        bridge.handleToolCall(name: "ask_hermes", callID: "del-fresh-2",
                              arguments: .object(["request": .string("Check disk space")]), actions: actions)
        #expect(bridge.isConsultActive)
        #expect(bridge.activeDelegationID == "del-fresh-2")
        #expect(bridge.ownedTurnID == "live-chat-stop-2")
        #expect(actions.redirected.isEmpty)
    }

    @Test func transcriptionPrivacyAndLegacyKeyOnlyGuidanceMatchServerCapabilities() {
        // Transcription privacy clause across device vs gateway choices and availability.
        let deviceClause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: false, gatewayTranscribes: true, device: "iPhone"
        )
        #expect(deviceClause.contains("this iPhone"))
        #expect(!deviceClause.contains("gateway"))

        let gatewayReadyClause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: true, gatewayTranscribes: true, device: "iPhone"
        )
        #expect(gatewayReadyClause.contains("gateway"))
        #expect(!gatewayReadyClause.contains("this iPhone"))
        #expect(!gatewayReadyClause.contains("locally"))

        let gatewayUnavailableClause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: true, gatewayTranscribes: false, device: "iPhone"
        )
        #expect(gatewayUnavailableClause.contains("this iPhone"))
        #expect(gatewayUnavailableClause.contains("gateway"))

        let gatewayUnknownClause = VoiceSetupRules.hermesVoiceTranscriptionClause(
            wantsGatewayTranscription: true, gatewayTranscribes: nil, device: "iPhone"
        )
        #expect(gatewayUnknownClause.contains("Transcribe on"))
        #expect(!gatewayUnknownClause.contains("locally"))

        // Setup fallback copy reflects gateway transcription when enabled and available.
        let legacyUnavailable = VoiceLiveStatus(mode: "gpt-live", available: false, reason: "OPENAI_API_KEY is not set", engines: nil)
        var factsGatewaySTT = VoiceFacts(
            speechProvider: "edge",
            speechVoice: "en-US-AriaNeural",
            transcriptionProvider: "openai",
            wantsLiveTranscription: true,
            liveTranscriptionOn: true,
            liveTranscriptionAvailable: true
        )
        factsGatewaySTT.botModeConnected = true
        factsGatewaySTT.live = legacyUnavailable
        let statuses = VoiceSetupRules.statuses(factsGatewaySTT, device: "iPhone")
        let callStatus = statuses.first { $0.id == "voice.call" }
        #expect(callStatus?.fallback?.contains("streams to the gateway to transcribe") == true)
        #expect(callStatus?.fallback?.contains("transcribes on this iPhone") == false)
        // Legacy key-only gateway (`listsEngines == false`) must NOT recommend ChatGPT sign-in.
        let allStepText = (callStatus?.steps ?? []).map { "\($0.text) \($0.command ?? "")" }.joined(separator: "\n")
        #expect(allStepText.contains("OPENAI_API_KEY"))
        #expect(!allStepText.contains("ChatGPT"))
        #expect(!allStepText.contains("hermes model"))

        // Modern multi-engine gateway (`listsEngines == true`) still offers sign-in guidance.
        let modernUnavailable = VoiceLiveStatus(
            mode: "gpt-live", available: false, reason: "No credentials",
            engines: [.gptLive: .init(available: false, reason: "No credentials")]
        )
        var modernFacts = VoiceFacts(
            speechProvider: "edge",
            speechVoice: "en-US-AriaNeural",
            transcriptionProvider: "openai",
            wantsLiveTranscription: false,
            liveTranscriptionOn: false,
            liveTranscriptionAvailable: false
        )
        modernFacts.botModeConnected = true
        modernFacts.live = modernUnavailable
        let modernCall = VoiceSetupRules.statuses(modernFacts, device: "iPhone").first { $0.id == "voice.call" }
        let modernStepText = (modernCall?.steps ?? []).map { "\($0.text) \($0.command ?? "")" }.joined(separator: "\n")
        #expect(modernStepText.contains("OPENAI_API_KEY"))
        #expect(modernStepText.contains("ChatGPT"))
    }

    @Test func legacyChainedStatusReportsHermesVoiceReadyAndNeverFalselyMarksGPTLiveReady() throws {
        // Exact legacy v1.0.2 `mode: "chained"` payload: `available: true` describes Hermes Voice,
        // NOT GPT-Live key readiness.
        let legacyChainedJSON = try JSONDecoder().decode(
            JSONValue.self,
            from: Data(#"{"ok":true,"mode":"chained","available":true,"reason":null,"model":"gpt-live-1","voice":"marin"}"#.utf8)
        )
        let chained = VoiceLiveStatus(json: legacyChainedJSON)
        #expect(!chained.listsEngines)
        #expect(chained.selected == nil)
        #expect(chained.mode == "chained")
        #expect(chained.available)
        // Synthetic GPT-Live row must NOT inherit `available: true` or `hasAPIKey: true` from chained.
        let gptRow = try #require(chained.engines[.gptLive])
        #expect(!gptRow.available)
        #expect(!gptRow.hasAPIKey)

        // Setup status treats legacy chained as configured Off / Hermes Voice (ready, never "No live voice engine can start").
        var factsNoKey = VoiceFacts(speechProvider: "edge", speechVoice: "en-US-AriaNeural", keysSet: [])
        factsNoKey.botModeConnected = true
        factsNoKey.live = chained
        let callNoKey = try #require(VoiceSetupRules.statuses(factsNoKey, device: "iPhone").first { $0.id == "voice.call" })
        #expect(callNoKey.state == .ready)
        #expect(callNoKey.detail == "Off · Talk uses Hermes Voice")
        #expect(VoiceSetupRules.legacyGPTLiveAccess(live: chained, keysSet: []) == .unverifiedChained)

        // Transcription-only VOICE_TOOLS_OPENAI_KEY is NOT a GPT-Live credential: legacy chained
        // must stay unverified rather than falsely claiming GPT-Live is Ready.
        #expect(VoiceSetupRules.legacyGPTLiveAccess(live: chained, keysSet: ["VOICE_TOOLS_OPENAI_KEY"]) == .unverifiedChained)

        // With separate `/api/env` evidence of OPENAI_API_KEY, GPT-Live reports ready API key while
        // mode stays Hermes Voice.
        var factsWithKey = VoiceFacts(speechProvider: "edge", speechVoice: "en-US-AriaNeural", keysSet: ["OPENAI_API_KEY"])
        factsWithKey.botModeConnected = true
        factsWithKey.live = chained
        let callWithKey = try #require(VoiceSetupRules.statuses(factsWithKey, device: "iPhone").first { $0.id == "voice.call" })
        #expect(callWithKey.state == .ready)
        #expect(callWithKey.detail == "Off · Talk uses Hermes Voice")
        #expect(VoiceSetupRules.legacyGPTLiveAccess(live: chained, keysSet: ["OPENAI_API_KEY"]) == .readyAPIKey)

        // Legacy `mode: "gpt-live"` with missing key still reports `.notSetUp` + `.missingAPIKey`,
        // and with key reports `.ready` + `.readyAPIKey`.
        let legacyGPTMissing = VoiceLiveStatus(mode: "gpt-live", available: false, reason: "no OpenAI API key")
        #expect(legacyGPTMissing.engines[.gptLive]?.available == false)
        #expect(VoiceSetupRules.legacyGPTLiveAccess(live: legacyGPTMissing, keysSet: []) == .missingAPIKey(reason: "no OpenAI API key"))

        let legacyGPTReady = VoiceLiveStatus(mode: "gpt-live", available: true, model: "gpt-live-1", voice: "cedar")
        #expect(legacyGPTReady.engines[.gptLive]?.available == true)
        #expect(legacyGPTReady.engines[.gptLive]?.hasAPIKey == true)
        #expect(VoiceSetupRules.legacyGPTLiveAccess(live: legacyGPTReady, keysSet: []) == .readyAPIKey)
    }

    @Test func queuedBehindTurnRepurposesProvisionalTurnWithoutStoppingOrRedirectingRemote() throws {
        // Subtest A: cancel_hermes after prompt.submit answers .queuedBehindTurn (both with and
        // without an intervening sync) must NEVER stop the repurposed remote turn.
        for runSyncBeforeCancel in [false, true] {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-provisional") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-remote-1",
                                  arguments: .object(["request": .string("Check backups")]), actions: actions)
            #expect(bridge.ownedTurnID == "live-provisional")

            // Simulate ConversationModel.hermesTook(.queuedBehindTurn): provisional live id is
            // repurposed for the other device's running turn and our ask is held with a token.
            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Check backups", heldToken: heldToken
            ))
            #expect(repurposed.heldToken == heldToken)
            #expect(repurposed.isRemoteTurn)
            heldQueue.hold("Check backups", item: "Check backups", isTextOnly: true, voiceRedirectToken: heldToken)
            actions.snapshot.liveTurnID = "live-provisional"
            actions.snapshot.liveUserText = "Another device's task"
            actions.snapshot.repurposedProvisionalTurns["live-provisional"] = repurposed

            if runSyncBeforeCancel {
                let completedBeforeCancel = bridge.sync(snapshot: actions.snapshot, actions: actions)
                #expect(!completedBeforeCancel)
                #expect(bridge.ownedTurnID == nil)
                #expect(bridge.isConsultActive)
            }

            bridge.handleToolCall(name: "cancel_hermes", callID: "call-cancel-1", arguments: nil, actions: actions)
            #expect(actions.stopped.isEmpty)
            #expect(actions.redirected.isEmpty)
            #expect(!bridge.isConsultActive)
            #expect(bridge.cancelledHeldTokens == [heldToken])
            let cancelOutput = try #require(actions.toolOutputs.last(where: { $0.0 == "call-cancel-1" })?.1)
            #expect(cancelOutput["status"]?.stringValue == "cancel_pending")
            #expect(cancelOutput["note"]?.stringValue?.contains("queued") == true)

            // Remote turn finishes and Hermes drains our cancelled ask via beginRemoteTurn +
            // takeExpectedFromGateway (setting isRemoteTurn = true and promotedHeldTurns[heldToken]).
            var turnControl = VoiceTurnControl()
            actions.snapshot.settledTurns.append(.init(id: "live-provisional", userText: "Another device's task", answer: "Remote done."))
            let promoted = heldQueue.takePromoted(into: "live-cancelled-ask")
            for (tok, tid) in promoted.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-cancelled-ask"
            actions.snapshot.liveUserText = "Check backups"
            _ = turnControl.beginRemoteTurn(liveID: "live-cancelled-ask", promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values))

            // Bridge immediately requests stopOwnedTurn on promotion, and VoiceTurnControl permits
            // stopping the proven promoted voice turn even though isRemoteTurn is true.
            let promotedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!promotedSync)
            #expect(actions.stopped == ["live-cancelled-ask"])
            #expect(bridge.cancelledHeldTokens.isEmpty)
            let stopDecision = turnControl.requestStop(
                turnID: "live-cancelled-ask",
                currentLiveTurnID: "live-cancelled-ask",
                isRemoteTurn: true,
                promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values)
            )
            #expect(stopDecision == .stopNow)

            // When the stopped successor settles, bridge swallows it and never speaks its reply.
            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns.append(.init(id: "live-cancelled-ask", userText: "Check backups", answer: "Partial backup output.", wasInterrupted: true))
            let settledCancelled = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(settledCancelled)
            #expect(actions.spoken.isEmpty)
            #expect(!bridge.isConsultActive)
        }

        // Subtest B: steer_hermes after .queuedBehindTurn must NEVER redirect or stop the remote
        // turn; our held ask stays tracked through remote settlement and actual promotion.
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        var heldQueue = GatewayHeldQueue<String>()
        var submitCount = 0
        let localSteerID = UUID()
        actions.onSubmit = { _, _ in
            submitCount += 1
            if submitCount == 1 { return .started(turnID: "live-provisional") }
            actions.snapshot.queuedIDs.insert(localSteerID)
            return .queued(queuedID: localSteerID)
        }
        bridge.handleToolCall(name: "ask_hermes", callID: "call-remote-2",
                              arguments: .object(["request": .string("Check backups")]), actions: actions)
        let heldToken = UUID()
        let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
            outcome: .queuedBehindTurn, text: "Check backups", heldToken: heldToken
        ))
        heldQueue.hold("Check backups", item: "Check backups", isTextOnly: true, voiceRedirectToken: heldToken)
        actions.snapshot.liveTurnID = "live-provisional"
        actions.snapshot.liveUserText = "Another device's task"
        actions.snapshot.repurposedProvisionalTurns["live-provisional"] = repurposed

        // Steer while remote turn is still running -> must NOT redirect or stop remote turn.
        bridge.handleToolCall(name: "steer_hermes", callID: "call-steer-remote",
                              arguments: .object(["message": .string("Also check logs")]), actions: actions)
        #expect(actions.redirected.isEmpty)
        #expect(actions.stopped.isEmpty)
        #expect(bridge.ownedTurnID == nil)
        #expect(bridge.ownedQueuedIDs == [localSteerID])

        // Remote turn settles -> must NOT complete our consult.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.settledTurns.append(.init(id: "live-provisional", userText: "Another device's task", answer: "Remote done."))
        let remoteSettledCompleted = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!remoteSettledCompleted)
        #expect(actions.spoken.isEmpty)
        #expect(bridge.isConsultActive)

        // Our gateway-held ask now promotes through production GatewayHeldQueue.takePromoted.
        let promoted1 = heldQueue.takePromoted(into: "live-our-ask")
        for (token, tid) in promoted1.promotedTokens { actions.snapshot.promotedHeldTurns[token] = tid }
        actions.snapshot.liveTurnID = "live-our-ask"
        actions.snapshot.liveUserText = "Check backups"
        let askPromotedCompleted = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!askPromotedCompleted)
        #expect(bridge.ownedTurnID == "live-our-ask")

        // Our ask settles while localSteerID is still queued -> stays active until localSteerID runs.
        actions.snapshot.liveTurnID = nil
        actions.snapshot.settledTurns.append(.init(id: "live-our-ask", userText: "Check backups", answer: "Backups OK."))
        let askSettledCompleted = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!askSettledCompleted)
        #expect(actions.spoken.isEmpty)
        #expect(bridge.isConsultActive)

        // Local steer promotes and completes -> Talk announces the final result.
        actions.snapshot.queuedIDs.remove(localSteerID)
        actions.snapshot.promotedFromQueuedID = localSteerID
        actions.snapshot.promotedQueuedTurns[localSteerID] = "live-our-steer"
        actions.snapshot.liveTurnID = "live-our-steer"
        actions.snapshot.liveUserText = "Also check logs"
        let steerPromotedCompleted = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!steerPromotedCompleted)
        actions.snapshot.liveTurnID = nil
        actions.snapshot.promotedFromQueuedID = nil
        actions.snapshot.settledTurns.append(.init(id: "live-our-steer", userText: "Also check logs", answer: "Logs are clean."))
        let steerSettledCompleted = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(steerSettledCompleted)
        #expect(actions.spoken.map(\.0) == ["Logs are clean."])
        #expect(!bridge.isConsultActive)
    }

    @Test func gatewayHeldQueueEnvelopeBoundariesJoinedAndSeparateThroughProductionMapping() {
        // Case A: real Hermes startup/compaction consecutive text-only redirects join into one
        // envelope in GatewayHeldQueue.hold, so takePromoted maps both tokens to that single turn.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-join",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred"
            actions.snapshot.liveUserText = "Inspect host"

            let t1 = UUID()
            let t2 = UUID()
            var rCount = 0
            actions.onRedirect = { _, _, _ in
                rCount += 1
                return .redirected(token: rCount == 1 ? t1 : t2, successorID: nil)
            }
            bridge.handleToolCall(name: "steer_hermes", callID: "s1",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "s2",
                                  arguments: .object(["message": .string("Check memory")]), actions: actions)

            // Both redirects resolve to .heldByHermes and enter the real GatewayHeldQueue as text-only.
            heldQueue.hold("Check disk", item: nil, isTextOnly: true, voiceRedirectToken: t1)
            heldQueue.hold("Check memory", item: nil, isTextOnly: true, voiceRedirectToken: t2)
            #expect(heldQueue.envelopes.count == 1)
            actions.snapshot.redirectResolutions[t1] = .heldByHermes
            actions.snapshot.redirectResolutions[t2] = .heldByHermes
            let joinHeldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!joinHeldSync)

            // Predecessor settles; Hermes drains the single joined envelope via takePromoted.
            actions.snapshot.settledTurns.append(.init(id: "live-pred", userText: "Inspect host", answer: "Old."))
            let drained = heldQueue.takePromoted(into: "live-joined")
            #expect(heldQueue.isEmpty)
            #expect(drained.promotedTokens[t1] == "live-joined")
            #expect(drained.promotedTokens[t2] == "live-joined")
            for (tok, tid) in drained.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-joined"
            actions.snapshot.liveUserText = "Check disk\n\nCheck memory"
            let joinPromotedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!joinPromotedSync)
            #expect(bridge.ownedTurnID == "live-joined")

            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns.append(.init(id: "live-joined", userText: "Check disk\n\nCheck memory", answer: "Disk and memory look healthy."))
            let joinCompletedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(joinCompletedSync)
            #expect(actions.spoken.map(\.0) == ["Disk and memory look healthy."])
            #expect(!bridge.isConsultActive)
        }

        // Case B: separate envelopes (e.g. non-text-only head envelope) MUST drain one envelope
        // per turn so the bridge never completes early on envelope #1 while envelope #2 waits.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-sep") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-sep",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-sep"
            actions.snapshot.liveUserText = "Inspect host"

            let t1 = UUID()
            let t2 = UUID()
            var rCount = 0
            actions.onRedirect = { _, _, _ in
                rCount += 1
                return .redirected(token: rCount == 1 ? t1 : t2, successorID: nil)
            }
            bridge.handleToolCall(name: "steer_hermes", callID: "sep1",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)
            bridge.handleToolCall(name: "steer_hermes", callID: "sep2",
                                  arguments: .object(["message": .string("Check memory")]), actions: actions)

            // Non-text-only head forces separate envelopes in GatewayHeldQueue.hold.
            heldQueue.hold("Check disk", item: nil, isTextOnly: false, voiceRedirectToken: t1)
            heldQueue.hold("Check memory", item: nil, isTextOnly: true, voiceRedirectToken: t2)
            #expect(heldQueue.envelopes.count == 2)
            actions.snapshot.redirectResolutions[t1] = .heldByHermes
            actions.snapshot.redirectResolutions[t2] = .heldByHermes
            let sepHeldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!sepHeldSync)

            // Drain envelope #1 only.
            actions.snapshot.settledTurns.append(.init(id: "live-pred-sep", userText: "Inspect host", answer: "Old."))
            let drained1 = heldQueue.takePromoted(into: "live-sep-1")
            #expect(heldQueue.envelopes.count == 1)
            #expect(drained1.promotedTokens == [t1: "live-sep-1"])
            for (tok, tid) in drained1.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-sep-1"
            actions.snapshot.liveUserText = "Check disk"
            let sep1PromotedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!sep1PromotedSync)
            #expect(bridge.ownedTurnID == "live-sep-1")

            // Envelope #1 finishes while envelope #2 is still held -> MUST NOT speak or complete!
            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns.append(.init(id: "live-sep-1", userText: "Check disk", answer: "Disk 50% full."))
            let sep1SettledSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!sep1SettledSync)
            #expect(actions.spoken.isEmpty)
            #expect(bridge.isConsultActive)

            // Drain envelope #2 and finish -> now Talk completes with envelope #2's reply.
            let drained2 = heldQueue.takePromoted(into: "live-sep-2")
            #expect(heldQueue.isEmpty)
            #expect(drained2.promotedTokens == [t2: "live-sep-2"])
            for (tok, tid) in drained2.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-sep-2"
            actions.snapshot.liveUserText = "Check memory"
            let sep2PromotedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!sep2PromotedSync)
            #expect(bridge.ownedTurnID == "live-sep-2")

            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns.append(.init(id: "live-sep-2", userText: "Check memory", answer: "Memory is 8 GB free."))
            let sep2CompletedSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(sep2CompletedSync)
            #expect(actions.spoken.map(\.0) == ["Memory is 8 GB free."])
            #expect(!bridge.isConsultActive)
        }
    }

    @Test func secondSteerQueuedAfterHeldRedirectPreservesOwnershipForCancelBeforeAndAfterPromotion() {
        for cancelAfterPromotion in [false, true] {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            var submitCount = 0
            let steer2QueuedID = UUID()
            actions.onSubmit = { _, _ in
                submitCount += 1
                if submitCount == 1 { return .started(turnID: "live-pred") }
                actions.snapshot.queuedIDs.insert(steer2QueuedID)
                return .queued(queuedID: steer2QueuedID)
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-hc",
                                  arguments: .object(["request": .string("Run audit")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred"
            actions.snapshot.liveUserText = "Run audit"

            // Steer #1 resolves to .heldByHermes; sync runs while predecessor is still live -> ownedTurnID becomes nil.
            let t1 = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: t1, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-s1",
                                  arguments: .object(["message": .string("Check auth")]), actions: actions)
            heldQueue.hold("Check auth", item: nil, isTextOnly: true, voiceRedirectToken: t1)
            actions.snapshot.redirectResolutions[t1] = .heldByHermes
            let heldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!heldSync)
            #expect(bridge.ownedTurnID == nil)

            // Steer #2 falls through to submitNewDelegation -> .queued(steer2QueuedID) behind live-pred.
            bridge.handleToolCall(name: "steer_hermes", callID: "call-s2",
                                  arguments: .object(["message": .string("Also check TLS")]), actions: actions)
            #expect(bridge.ownedQueuedIDs == [steer2QueuedID])

            if cancelAfterPromotion {
                // Predecessor settles and steer #1 promotes to live-steer-1 (NO intervening sync before cancel).
                actions.snapshot.settledTurns.append(.init(id: "live-pred", userText: "Run audit", answer: "Partial."))
                let drained = heldQueue.takePromoted(into: "live-steer-1")
                for (tok, tid) in drained.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
                actions.snapshot.liveTurnID = "live-steer-1"
                actions.snapshot.liveUserText = "Check auth"
            }

            bridge.handleToolCall(name: "cancel_hermes", callID: "call-cancel", arguments: nil, actions: actions)
            #expect(actions.withdrawn == [steer2QueuedID])
            if cancelAfterPromotion {
                #expect(actions.stopped == ["live-steer-1"])
            } else {
                #expect(actions.stopped == ["live-pred"])
            }
            #expect(!bridge.isConsultActive)
        }
    }

    @Test func heldRedirectCompletedDuringSocketOutageReconcilesFromStoredTranscriptOnReconnect() throws {
        // Case A: held correction ran and finished while the Bot Mode socket was down; idle
        // reattach empties gatewayHeld and reconciles against stored messages so Talk settles cleanly.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-outage") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-outage-1",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-outage"
            actions.snapshot.liveUserText = "Check disk"

            let token = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-outage-steer",
                                  arguments: .object(["message": .string("Check /var only")]), actions: actions)
            heldQueue.hold("Check /var only", item: "Check /var only", isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            let outageHeldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!outageHeldSync)

            // Socket drops, correction runs & finishes on server, idle reattach gets head == nil.
            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Check disk")),
                SessionMessage(id: 11, role: "assistant", content: .text("Old reply.")),
                SessionMessage(id: 12, role: "user", content: .text("Check /var only")),
                SessionMessage(id: 13, role: "assistant", content: .text("Found 12 GB free in /var.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.givenBack.isEmpty)
            #expect(reconciled.promotedStoredTurns == [token: "tm13"])
            #expect(reconciled.withdrawnTokens.isEmpty)

            // Folded stored transcript + promotedStoredTurns enter ConversationSnapshot (using real TranscriptBuilder.build).
            actions.snapshot.liveTurnID = nil
            actions.snapshot.promotedHeldTurns.merge(reconciled.promotedStoredTurns) { _, new in new }
            var lastUser = ""
            var settled: [LiveDelegationBridge.SettledTurn] = []
            for item in TranscriptBuilder.build(stored) {
                switch item {
                case .user(let u): lastUser = u.text
                case .assistant(let t): settled.append(.init(id: t.id, userText: lastUser, answer: t.answer))
                default: break
                }
            }
            actions.snapshot.settledTurns = settled
            let outageReconnectSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(outageReconnectSync)
            #expect(actions.spoken.map(\.0) == ["Found 12 GB free in /var."])
            #expect(!bridge.isConsultActive)
        }

        // Case B: idle reattach finds the user row ran (or chat unreadable) with NO unambiguous
        // settled assistant reply -> token resolves to withdrawnTokens so Talk terminates cleanly.
        for stored: [SessionMessage]? in [
            nil,
            [
                SessionMessage(id: 10, role: "user", content: .text("Check disk")),
                SessionMessage(id: 11, role: "assistant", content: .text("Old reply.")),
                SessionMessage(id: 12, role: "user", content: .text("Check /var only")),
            ],
        ] {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-unres") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-outage-2",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-unres"
            actions.snapshot.liveUserText = "Check disk"

            let token = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-outage-steer2",
                                  arguments: .object(["message": .string("Check /var only")]), actions: actions)
            heldQueue.hold("Check /var only", item: "Check /var only", isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            let unresolvedHeldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!unresolvedHeldSync)

            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns.isEmpty)
            #expect(reconciled.withdrawnTokens == [token])

            actions.snapshot.liveTurnID = nil
            actions.snapshot.withdrawnHeldTokens.formUnion(reconciled.withdrawnTokens)
            let unresolvedReconnectSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!unresolvedReconnectSync)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)
        }
    }

    @Test func preReceiptCancelAndSteerDeferUntilGatewayReceiptAndProtectRemoteTurn() throws {
        let aside = VoiceAside.live

        // (a) Pre-receipt cancel_hermes + delayed .queuedBehindTurn:
        // Zero stopBotTurn sent while unconfirmed or on repurpose; held token preserved into
        // cancelledHeldTokens and stopped immediately on later promotion.
        do {
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            var sentStops: [String] = []
            var isRemoteTurn = false

            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-prov-a", requiresGatewayReceipt: true)
                return .started(turnID: "live-prov-a")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "ask-a",
                                  arguments: .object(["request": .string("Check backups")]), actions: actions)
            actions.snapshot.liveTurnID = "live-prov-a"
            actions.snapshot.liveUserText = "Check backups"

            // User cancels BEFORE prompt.submit receipt arrives.
            bridge.handleToolCall(name: "cancel_hermes", callID: "cancel-a", arguments: nil, actions: actions)
            #expect(actions.stopped == ["live-prov-a"])
            let preReceiptStop = control.requestStop(
                turnID: "live-prov-a", currentLiveTurnID: "live-prov-a",
                isRemoteTurn: isRemoteTurn, promotedVoiceTurnIDs: []
            )
            #expect(preReceiptStop == .deferUntilConfirmed)
            #expect(sentStops.isEmpty)

            // Delayed .queuedBehindTurn arrives: repurposeProvisional discards deferred stop so
            // remote device's turn is NEVER interrupted.
            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Check backups", heldToken: heldToken
            ))
            let repurposeResult = control.repurposeProvisional(turnID: "live-prov-a", heldToken: heldToken)
            #expect(repurposeResult.hadDeferredStop)
            #expect(repurposeResult.droppedRedirects.isEmpty)
            #expect(control.cancelledHeldTokens == [heldToken])
            isRemoteTurn = true
            heldQueue.hold("Check backups", item: "Check backups", isTextOnly: true, voiceRedirectToken: heldToken)
            actions.snapshot.repurposedProvisionalTurns["live-prov-a"] = repurposed

            // Unrelated remote turn is strictly blocked from stop & redirect.
            #expect(control.requestStop(
                turnID: "live-prov-a", currentLiveTurnID: "live-prov-a",
                isRemoteTurn: isRemoteTurn, promotedVoiceTurnIDs: []
            ) == .reject)
            #expect(sentStops.isEmpty)

            // Sync transfers the cancelled provisional turn's heldToken into cancelledHeldTokens.
            let repurposeSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!repurposeSync)
            #expect(bridge.cancelledHeldTokens == [heldToken])

            // Remote turn finishes; our cancelled ask promotes via beginRemoteTurn -> stopped immediately.
            let drained = heldQueue.takePromoted(into: "live-held-after-cancel")
            for (tok, tid) in drained.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-held-after-cancel"
            _ = control.beginRemoteTurn(liveID: "live-held-after-cancel", promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values))
            let promoSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!promoSync)
            #expect(actions.stopped.last == "live-held-after-cancel")
            let promotedStop = control.requestStop(
                turnID: "live-held-after-cancel", currentLiveTurnID: "live-held-after-cancel",
                isRemoteTurn: true, promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values)
            )
            if promotedStop == .stopNow { sentStops.append("live-held-after-cancel") }
            #expect(sentStops == ["live-held-after-cancel"])
        }

        // (b) Pre-receipt cancel_hermes + delayed .started:
        // Zero stopBotTurn while unconfirmed; confirmSubmit triggers deferred stop immediately.
        do {
            var control = VoiceTurnControl()
            _ = control.beginSubmit(turnID: "live-prov-b", requiresGatewayReceipt: true)
            let preStop = control.requestStop(
                turnID: "live-prov-b", currentLiveTurnID: "live-prov-b",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            )
            #expect(preStop == .deferUntilConfirmed)
            let confirmed = control.confirmSubmit(turnID: "live-prov-b")
            #expect(confirmed.shouldStop)
            #expect(confirmed.deferredRedirects.isEmpty)
        }

        // (c) Pre-receipt steer_hermes + delayed .queuedBehindTurn:
        // Zero session.redirect dispatched while unconfirmed (both requestRedirect and
        // validateBeforeSend/canControl block it); repurposeProvisional drops the deferred token.
        do {
            var control = VoiceTurnControl()
            _ = control.beginSubmit(turnID: "live-prov-c", requiresGatewayReceipt: true)
            let token = UUID()
            let preSteer = control.requestRedirect(
                turnID: "live-prov-c", token: token, text: "Check logs too", aside: aside,
                delegationID: "ask-c", currentLiveTurnID: "live-prov-c", isRemoteTurn: false,
                promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
            )
            #expect(preSteer == .deferUntilConfirmed)
            // Dispatch-time recheck (`validateBeforeSend`) must also refuse while unconfirmed.
            #expect(!control.canControl(
                turnID: "live-prov-c", currentLiveTurnID: "live-prov-c",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            ))
            let repurposeResult = control.repurposeProvisional(turnID: "live-prov-c")
            #expect(repurposeResult.droppedRedirects == [token])
            #expect(repurposeResult.carriedRedirects.isEmpty)
            // After repurpose, validateBeforeSend / canControl refuses the remote turn.
            #expect(!control.canControl(
                turnID: "live-prov-c", currentLiveTurnID: "live-prov-c",
                isRemoteTurn: true, promotedVoiceTurnIDs: []
            ))
        }

        // (d) Pre-receipt steer_hermes + delayed .started:
        // Deferred while unconfirmed, then confirmSubmit releases the deferred redirect for
        // dispatch and canControl permits validateBeforeSend.
        do {
            var control = VoiceTurnControl()
            _ = control.beginSubmit(turnID: "live-prov-d", requiresGatewayReceipt: true)
            let token = UUID()
            let preSteer = control.requestRedirect(
                turnID: "live-prov-d", token: token, text: "Check logs too", aside: aside,
                delegationID: "ask-d", currentLiveTurnID: "live-prov-d", isRemoteTurn: false,
                promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
            )
            #expect(preSteer == .deferUntilConfirmed)
            let confirmed = control.confirmSubmit(turnID: "live-prov-d")
            #expect(!confirmed.shouldStop)
            #expect(confirmed.deferredRedirects.count == 1)
            #expect(confirmed.deferredRedirects.first?.token == token)
            #expect(confirmed.deferredRedirects.first?.text == "Check logs too")
            #expect(control.canControl(
                turnID: "live-prov-d", currentLiveTurnID: "live-prov-d",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            ))
        }
    }

    @Test func promotedVoiceCorrectionPermitsStopAndSteerWhileBlockingUnrelatedRemoteTurn() {
        let aside = VoiceAside.live
        var control = VoiceTurnControl()
        var heldQueue = GatewayHeldQueue<String>()
        let heldToken = UUID()
        heldQueue.hold("Check auth", item: nil, isTextOnly: true, voiceRedirectToken: heldToken)

        // 1. beginRemoteTurn promotes our held voice correction -> isRemoteTurn = true,
        //    promotedHeldTurns[heldToken] = "live-promoted-1". Both Stop and Steer MUST succeed.
        let drained = heldQueue.takePromoted(into: "live-promoted-1")
        let promotedIDs = Set(drained.promotedTokens.values)
        #expect(promotedIDs == ["live-promoted-1"])
        _ = control.beginRemoteTurn(liveID: "live-promoted-1", promotedVoiceTurnIDs: promotedIDs)

        let steerDecision = control.requestRedirect(
            turnID: "live-promoted-1", token: UUID(), text: "Also check TLS", aside: aside,
            delegationID: "del-1", currentLiveTurnID: "live-promoted-1", isRemoteTurn: true,
            promotedVoiceTurnIDs: promotedIDs, isWorking: true, isStopping: false, waitsForChat: false
        )
        #expect(steerDecision == .dispatchNow)
        #expect(control.canControl(
            turnID: "live-promoted-1", currentLiveTurnID: "live-promoted-1",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        ))
        let stopDecision = control.requestStop(
            turnID: "live-promoted-1", currentLiveTurnID: "live-promoted-1",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        )
        #expect(stopDecision == .stopNow)

        // 2. changeCourse replaces live-promoted-1 with live-promoted-2 while isRemoteTurn stays
        //    true -> advanceConfirmedTurn preserves Stop and Steer authority.
        control.advanceConfirmedTurn(from: "live-promoted-1", to: "live-promoted-2")
        #expect(control.canControl(
            turnID: "live-promoted-2", currentLiveTurnID: "live-promoted-2",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        ))
        #expect(control.requestStop(
            turnID: "live-promoted-2", currentLiveTurnID: "live-promoted-2",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        ) == .stopNow)

        // 3. Unrelated remote turn (another device starts a turn, not in promotedVoiceTurnIDs) ->
        //    BOTH Stop and Steer are strictly rejected.
        _ = control.beginRemoteTurn(liveID: "live-other-device", promotedVoiceTurnIDs: promotedIDs)
        #expect(!control.canControl(
            turnID: "live-other-device", currentLiveTurnID: "live-other-device",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        ))
        #expect(control.requestStop(
            turnID: "live-other-device", currentLiveTurnID: "live-other-device",
            isRemoteTurn: true, promotedVoiceTurnIDs: promotedIDs
        ) == .reject)
        #expect(control.requestRedirect(
            turnID: "live-other-device", token: UUID(), text: "Hijack", aside: aside,
            delegationID: "del-1", currentLiveTurnID: "live-other-device", isRemoteTurn: true,
            promotedVoiceTurnIDs: promotedIDs, isWorking: true, isStopping: false, waitsForChat: false
        ) == .reject)
    }

    @Test func heldRedirectReconnectIgnoresPartialLookalikeMatchesAndTerminatesOnAmbiguity() throws {
        // Case A: earlier lookalike row "Check disk quotas" followed by exact "Check disk" ->
        // reconcile MUST skip the lookalike and complete Talk on the exact "Check disk" reply.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-lk1") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-lk-1",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-lk1"
            actions.snapshot.liveUserText = "Inspect host"

            let token = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-lk-s1",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)
            heldQueue.hold("Check disk", item: "Check disk", isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            let heldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!heldSync)

            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Inspect host")),
                SessionMessage(id: 11, role: "assistant", content: .text("Predecessor.")),
                SessionMessage(id: 12, role: "user", content: .text("Check disk quotas")),
                SessionMessage(id: 13, role: "assistant", content: .text("Quotas are 80%.")),
                SessionMessage(id: 14, role: "user", content: .text("Check disk")),
                SessionMessage(id: 15, role: "assistant", content: .text("Disk has 12 GB free.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.givenBack.isEmpty)
            #expect(reconciled.promotedStoredTurns == [token: "tm15"])
            #expect(reconciled.withdrawnTokens.isEmpty)

            actions.snapshot.liveTurnID = nil
            actions.snapshot.promotedHeldTurns.merge(reconciled.promotedStoredTurns) { _, new in new }
            var lastUser = ""
            var settled: [LiveDelegationBridge.SettledTurn] = []
            for item in TranscriptBuilder.build(stored) {
                switch item {
                case .user(let u): lastUser = u.text
                case .assistant(let t): settled.append(.init(id: t.id, userText: lastUser, answer: t.answer))
                default: break
                }
            }
            actions.snapshot.settledTurns = settled
            let completed = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(completed)
            #expect(actions.spoken.map(\.0) == ["Disk has 12 GB free."])
            #expect(!bridge.isConsultActive)
        }

        // Case B: earlier lookalike row "Check disk quotas" with NO later exact "Check disk" row ->
        // reconcile does NOT match the lookalike, gives back the entry, marks token withdrawn, and
        // Talk terminates cleanly instead of stranding.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-lk2") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-lk-2",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-lk2"
            actions.snapshot.liveUserText = "Inspect host"

            let token = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-lk-s2",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)
            heldQueue.hold("Check disk", item: "Check disk", isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            let heldSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!heldSync)

            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Inspect host")),
                SessionMessage(id: 11, role: "assistant", content: .text("Predecessor.")),
                SessionMessage(id: 12, role: "user", content: .text("Check disk quotas")),
                SessionMessage(id: 13, role: "assistant", content: .text("Quotas are 80%.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.givenBack.map(\.entry.line) == ["Check disk"])
            #expect(reconciled.promotedStoredTurns.isEmpty)
            #expect(reconciled.withdrawnTokens == [token])

            actions.snapshot.liveTurnID = nil
            actions.snapshot.withdrawnHeldTokens.formUnion(reconciled.withdrawnTokens)
            let completed = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!completed)
            #expect(!bridge.isConsultActive)
            #expect(actions.spoken.isEmpty)
        }

        // Case C: ambiguous duplicate exact rows in storage for a single held entry ->
        // reconcile marks token withdrawn instead of speaking a potentially wrong reply.
        do {
            var heldQueue = GatewayHeldQueue<String>()
            let token = UUID()
            heldQueue.hold("Check disk", item: "Check disk", isTextOnly: true, after: 9, voiceRedirectToken: token)
            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Inspect host")),
                SessionMessage(id: 11, role: "assistant", content: .text("Predecessor.")),
                SessionMessage(id: 12, role: "user", content: .text("Check disk")),
                SessionMessage(id: 13, role: "assistant", content: .text("First disk check.")),
                SessionMessage(id: 14, role: "user", content: .text("Check disk")),
                SessionMessage(id: 15, role: "assistant", content: .text("Second disk check.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns.isEmpty)
            #expect(reconciled.withdrawnTokens == [token])
        }
    }

    @Test func lostReceiptRecoveryRequiresPositiveOwnershipAndNeverControlsUnrelatedRecentTurn() throws {
        // Another device started "Check billing" 5 seconds before our voice ask "Check disk".
        // Socket drops before prompt.submit receipt; LostPrompt.wasTaken returns true on time alone.
        let sentAt = Date(timeIntervalSince1970: 1_700_000_000)
        let otherTurnStartedAt = sentAt.addingTimeInterval(-5)
        let lost = LostPrompt(knownNewestID: 10, sentAt: sentAt)
        #expect(lost.wasTaken(running: true, turnStartedAt: otherTurnStartedAt))
        #expect(lost.finding(running: true, turnStartedAt: otherTurnStartedAt, messages: nil) == .taken)

        // Positive ownership check MUST reject:
        // (1) different inflight user text + our ask queued in head
        #expect(!VoiceTurnControl.hasPositiveRecoveredOwnership(
            submittedPrompt: "Check disk",
            inflightUser: "Check billing",
            queuedHead: "Check disk"
        ))
        // (2) missing inflight user text (time-only heuristic on older gateway)
        #expect(!VoiceTurnControl.hasPositiveRecoveredOwnership(
            submittedPrompt: "Check disk",
            inflightUser: nil,
            queuedHead: nil
        ))
        // (3) same words running AND our ask queued in head
        #expect(!VoiceTurnControl.hasPositiveRecoveredOwnership(
            submittedPrompt: "Check disk",
            inflightUser: "Check disk",
            queuedHead: "Check disk"
        ))

        // Deferred Cancel and Steer must NOT touch the unrelated running turn on lost-receipt recovery.
        var control = VoiceTurnControl()
        var bridge = LiveDelegationBridge()
        let actions = FakeActions()
        _ = control.beginSubmit(turnID: "live-lost-1", requiresGatewayReceipt: true)
        actions.onSubmit = { _, _ in .started(turnID: "live-lost-1") }
        bridge.handleToolCall(name: "ask_hermes", callID: "call-lost-ask",
                              arguments: .object(["request": .string("Check disk")]), actions: actions)
        actions.snapshot.liveTurnID = "live-lost-1"
        actions.snapshot.liveUserText = "Check disk"

        let steerToken = UUID()
        actions.onRedirect = { turnID, text, aside in
            let decision = control.requestRedirect(
                turnID: turnID, token: steerToken, text: text, aside: aside,
                delegationID: "call-lost-ask", currentLiveTurnID: "live-lost-1", isRemoteTurn: false,
                promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
            )
            #expect(decision == .deferUntilConfirmed)
            return .redirected(token: steerToken, successorID: nil)
        }
        bridge.handleToolCall(name: "steer_hermes", callID: "call-lost-steer",
                              arguments: .object(["message": .string("Include /var")]), actions: actions)

        // Pre-receipt cancel also defers instead of interrupting.
        let deferredStop = control.requestStop(
            turnID: "live-lost-1", currentLiveTurnID: "live-lost-1",
            isRemoteTurn: false, promotedVoiceTurnIDs: []
        )
        #expect(deferredStop == .deferUntilConfirmed)

        // Lost-receipt recovery fails closed when positive ownership is absent:
        // zero stop sent, deferred redirect dropped + surfaced via systemNote, and later control blocked.
        let failResult = control.failClosedUnconfirmed(turnID: "live-lost-1")
        #expect(failResult.hadDeferredStop)
        #expect(failResult.droppedRedirects == [steerToken])
        #expect(!control.canControl(
            turnID: "live-lost-1", currentLiveTurnID: "live-lost-1",
            isRemoteTurn: false, promotedVoiceTurnIDs: []
        ))
        let rejectedStop = control.requestStop(
            turnID: "live-lost-1", currentLiveTurnID: "live-lost-1",
            isRemoteTurn: false, promotedVoiceTurnIDs: []
        )
        #expect(rejectedStop == .reject)
        for token in failResult.droppedRedirects { actions.snapshot.redirectResolutions[token] = .dropped }
        let syncAfterDrop = bridge.sync(snapshot: actions.snapshot, actions: actions)
        #expect(!syncAfterDrop)
        #expect(actions.notes.contains { $0.0.contains("could not be applied") && $0.0.contains("Include /var") })

        // Positive ownership check SUCCEEDS when inflight.user explicitly matches our prompt and
        // queuedHead does not hold it.
        #expect(VoiceTurnControl.hasPositiveRecoveredOwnership(
            submittedPrompt: "Check disk",
            inflightUser: "Check  disk",
            queuedHead: nil
        ))
    }

    @Test func provisionalCancelSurvivesLiveRowSettlementSnapshotAndHangUp() throws {
        // (a) Production-shaped snapshot where ConversationModel.rows includes the provisional
        // assistant row in `settledTurns` alongside `repurposedProvisionalTurns` in the same
        // snapshot (and even an earlier sync while liveTurnID == provisionalID).
        do {
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onMarkHeldTokenCancelled = { token in
                _ = control.markHeldTokenCancelled(token)
            }
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-prov-snap", requiresGatewayReceipt: true)
                return .started(turnID: "live-prov-snap")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-snap-1",
                                  arguments: .object(["request": .string("Check backups")]), actions: actions)
            actions.snapshot.liveTurnID = "live-prov-snap"
            actions.snapshot.liveUserText = "Check backups"
            // Simulate a live assistant row appearing in settledTurns while still streaming.
            actions.snapshot.settledTurns = [
                .init(id: "live-prov-snap", userText: "Check backups", answer: "", wasInterrupted: false),
            ]

            bridge.handleToolCall(name: "cancel_hermes", callID: "call-snap-cancel", arguments: nil, actions: actions)
            let preStopDecision = control.requestStop(
                turnID: "live-prov-snap", currentLiveTurnID: "live-prov-snap",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            )
            #expect(preStopDecision == .deferUntilConfirmed)

            // Sync #1 while still live and before busy receipt: must NOT wipe cancelledTurnIDs.
            let syncWhileLive = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!syncWhileLive)

            // Sync #2: delayed .queuedBehindTurn AND remote turn settlement arrive in ONE snapshot!
            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Check backups", heldToken: heldToken
            ))
            let repurposeRes = control.repurposeProvisional(turnID: "live-prov-snap", heldToken: heldToken)
            #expect(repurposeRes.hadDeferredStop)
            heldQueue.hold("Check backups", item: "Check backups", isTextOnly: true, voiceRedirectToken: heldToken)
            actions.snapshot.liveTurnID = nil
            actions.snapshot.repurposedProvisionalTurns["live-prov-snap"] = repurposed
            actions.snapshot.settledTurns = [
                .init(id: "live-prov-snap", userText: "Other device prompt", answer: "Other reply.", wasInterrupted: false),
            ]
            let syncOnRepurposeAndSettle = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(syncOnRepurposeAndSettle)
            #expect(bridge.cancelledHeldTokens == [heldToken])
            #expect(control.cancelledHeldTokens == [heldToken])

            // Remote turn is done; held ask promotes -> stopped immediately, reply swallowed.
            let drained = heldQueue.takePromoted(into: "live-held-snap-succ")
            for (tok, tid) in drained.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-held-snap-succ"
            let remoteRes = control.beginRemoteTurn(
                liveID: "live-held-snap-succ",
                promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values),
                promotedTokensForLive: Array(drained.promotedTokens.keys)
            )
            #expect(remoteRes.shouldStopImmediately)
            let promoSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!promoSync)
            #expect(actions.stopped.last == "live-held-snap-succ")
            #expect(actions.spoken.isEmpty)
        }

        // (b) User cancels a gateway-held ask AND hangs up (TalkSession.end() -> bridge.reset())
        // BEFORE Hermes promotes the held ask: ConversationModel's VoiceTurnControl retains the
        // cancelled held token and stops the successor immediately upon beginRemoteTurn.
        do {
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onMarkHeldTokenCancelled = { token in
                _ = control.markHeldTokenCancelled(token)
            }
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-prov-hangup", requiresGatewayReceipt: true)
                return .started(turnID: "live-prov-hangup")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-hu-1",
                                  arguments: .object(["request": .string("Run migration")]), actions: actions)
            actions.snapshot.liveTurnID = "live-prov-hangup"
            actions.snapshot.liveUserText = "Run migration"

            // Delayed .queuedBehindTurn arrives first (before cancel).
            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Run migration", heldToken: heldToken
            ))
            _ = control.repurposeProvisional(turnID: "live-prov-hangup", heldToken: heldToken)
            heldQueue.hold("Run migration", item: "Run migration", isTextOnly: true, voiceRedirectToken: heldToken)
            actions.snapshot.repurposedProvisionalTurns["live-prov-hangup"] = repurposed
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)

            // User cancels while held -> bridge returns cancel_pending AND persists token in control.
            bridge.handleToolCall(name: "cancel_hermes", callID: "call-hu-cancel", arguments: nil, actions: actions)
            #expect(actions.markedCancelledHeldTokens == [heldToken])
            #expect(control.cancelledHeldTokens == [heldToken])

            // User hangs up (TalkSession.end() calls delegationBridge.reset()) BEFORE promotion!
            bridge.reset()
            #expect(bridge.cancelledHeldTokens.isEmpty)
            #expect(control.cancelledHeldTokens == [heldToken])

            // Later, remote turn ends and Hermes promotes the held ask via beginRemoteTurn ->
            // ConversationModel immediately stops the promoted successor even after hang-up.
            let drained = heldQueue.takePromoted(into: "live-after-hangup")
            let remoteRes = control.beginRemoteTurn(
                liveID: "live-after-hangup",
                promotedVoiceTurnIDs: Set(drained.promotedTokens.values),
                promotedTokensForLive: Array(drained.promotedTokens.keys)
            )
            #expect(remoteRes.shouldStopImmediately)
            #expect(control.cancelledHeldTokens.isEmpty)
        }
    }

    @Test func preReceiptSteerCarriesToHeldAskOnQueuedBehindTurnAndReportsDroppedSteers() throws {
        // (a) Pre-receipt steer_hermes acknowledges "steered", delayed .queuedBehindTurn carries
        // the steer onto heldToken (unrelated remote turn stays untouched), and promotion via
        // beginRemoteTurn dispatches the carried steer onto the owned successor.
        do {
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            var dispatchedRedirects: [(turnID: String, token: UUID, text: String)] = []

            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-prov-steer", requiresGatewayReceipt: true)
                return .started(turnID: "live-prov-steer")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-st-ask",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-prov-steer"
            actions.snapshot.liveUserText = "Check disk"

            let steerToken = UUID()
            actions.onRedirect = { turnID, text, aside in
                let decision = control.requestRedirect(
                    turnID: turnID, token: steerToken, text: text, aside: aside,
                    delegationID: "call-st-ask", currentLiveTurnID: "live-prov-steer", isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                #expect(decision == .deferUntilConfirmed)
                return .redirected(token: steerToken, successorID: nil)
            }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-st-steer",
                                  arguments: .object(["message": .string("Include /var only")]), actions: actions)
            let steerReply = try #require(actions.toolOutputs.first { $0.0 == "call-st-steer" }?.1)
            #expect(steerReply["status"]?.stringValue == "steered")
            #expect(dispatchedRedirects.isEmpty)

            // Delayed .queuedBehindTurn arrives: carries deferred steer onto heldToken, zero
            // redirects dispatched onto the unrelated running turn.
            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Check disk", heldToken: heldToken
            ))
            let repurposeRes = control.repurposeProvisional(turnID: "live-prov-steer", heldToken: heldToken)
            #expect(repurposeRes.droppedRedirects.isEmpty)
            #expect(repurposeRes.carriedRedirects.map(\.token) == [steerToken])
            #expect(dispatchedRedirects.isEmpty)
            #expect(!control.canControl(
                turnID: "live-prov-steer", currentLiveTurnID: "live-prov-steer",
                isRemoteTurn: true, promotedVoiceTurnIDs: []
            ))
            heldQueue.hold("Check disk", item: "Check disk", isTextOnly: true, voiceRedirectToken: heldToken)
            actions.snapshot.repurposedProvisionalTurns["live-prov-steer"] = repurposed
            let syncOnRepurpose = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(!syncOnRepurpose)
            #expect(actions.notes.isEmpty)

            // Remote turn finishes; Hermes promotes held ask into live-owned-succ -> beginRemoteTurn
            // dispatches the carried steer onto the owned successor!
            let drained = heldQueue.takePromoted(into: "live-owned-succ")
            for (tok, tid) in drained.promotedTokens { actions.snapshot.promotedHeldTurns[tok] = tid }
            actions.snapshot.liveTurnID = "live-owned-succ"
            actions.snapshot.liveUserText = "Check disk"
            let remoteRes = control.beginRemoteTurn(
                liveID: "live-owned-succ",
                promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values),
                promotedTokensForLive: Array(drained.promotedTokens.keys)
            )
            #expect(!remoteRes.shouldStopImmediately)
            #expect(remoteRes.redirectsToDispatch.map(\.token) == [steerToken])
            for deferred in remoteRes.redirectsToDispatch {
                #expect(control.canControl(
                    turnID: "live-owned-succ", currentLiveTurnID: "live-owned-succ",
                    isRemoteTurn: true, promotedVoiceTurnIDs: Set(actions.snapshot.promotedHeldTurns.values)
                ))
                dispatchedRedirects.append(("live-owned-succ", deferred.token, deferred.text))
            }
            #expect(dispatchedRedirects.count == 1)
            #expect(dispatchedRedirects[0].turnID == "live-owned-succ")
            #expect(dispatchedRedirects[0].text == "Include /var only")

            // Steer redirects live-owned-succ into live-steered-succ and finishes cleanly.
            actions.snapshot.redirectResolutions[steerToken] = .succeeded(successorTurnID: "live-steered-succ")
            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns = [
                .init(id: "live-prov-steer", userText: "Other device", answer: "Unrelated.", wasInterrupted: false),
                .init(id: "live-owned-succ", userText: "Check disk", answer: "Partial.", wasInterrupted: true),
                .init(id: "live-steered-succ", userText: "Include /var only", answer: "/var has 8 GB free.", wasInterrupted: false),
            ]
            let finalSync = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(finalSync)
            #expect(actions.spoken.map(\.0) == ["/var has 8 GB free."])
            #expect(!bridge.isConsultActive)
        }

        // (b) Held ask is withdrawn before promotion: carried steer resolves .dropped and bridge
        // explicitly notifies the live voice model instead of silently dropping the change.
        do {
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-prov-drop", requiresGatewayReceipt: true)
                return .started(turnID: "live-prov-drop")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-dr-ask",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-prov-drop"
            actions.snapshot.liveUserText = "Check disk"

            let steerToken = UUID()
            actions.onRedirect = { turnID, text, aside in
                _ = control.requestRedirect(
                    turnID: turnID, token: steerToken, text: text, aside: aside,
                    delegationID: "call-dr-ask", currentLiveTurnID: "live-prov-drop", isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                return .redirected(token: steerToken, successorID: nil)
            }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-dr-steer",
                                  arguments: .object(["message": .string("Check /tmp instead")]), actions: actions)

            let heldToken = UUID()
            let repurposed = try #require(LiveDelegationBridge.RepurposedProvisionalTurn.from(
                outcome: .queuedBehindTurn, text: "Check disk", heldToken: heldToken
            ))
            _ = control.repurposeProvisional(turnID: "live-prov-drop", heldToken: heldToken)
            actions.snapshot.repurposedProvisionalTurns["live-prov-drop"] = repurposed
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)

            // Held ask is withdrawn without running (e.g. Stop cleared gateway queue).
            let droppedTokens = control.withdrawHeldToken(heldToken)
            #expect(droppedTokens == [steerToken])
            actions.snapshot.redirectResolutions[steerToken] = .dropped
            actions.snapshot.withdrawnHeldTokens.insert(heldToken)
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(actions.notes.contains { $0.0.contains("could not be applied") && $0.0.contains("Check /tmp instead") })
            #expect(!bridge.isConsultActive)
        }
    }

    @Test func heldReconnectCompletesNormalizedWhitespaceAndCoalescedMultilineCorrections() throws {
        // Case A: normalized whitespace ("Check disk" held vs stored "Check  disk") reconciles
        // through GatewayHeldQueue.Dropped.reconcile AND completes in LiveDelegationBridge.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-ws") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-ws-1",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-ws"
            actions.snapshot.liveUserText = "Inspect host"

            let token = UUID()
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-ws-steer",
                                  arguments: .object(["message": .string("Check disk")]), actions: actions)
            heldQueue.hold("Check disk", item: "Check disk", isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)

            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Inspect host")),
                SessionMessage(id: 11, role: "assistant", content: .text("Predecessor.")),
                SessionMessage(id: 12, role: "user", content: .text("Check  disk")),
                SessionMessage(id: 13, role: "assistant", content: .text("Root disk has 18 GB free.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns == [token: "tm13"])

            actions.snapshot.liveTurnID = nil
            actions.snapshot.promotedHeldTurns.merge(reconciled.promotedStoredTurns) { _, new in new }
            actions.snapshot.settledTurns = [
                .init(id: "tm11", userText: "Inspect host", answer: "Predecessor."),
                .init(id: "tm13", userText: "Check  disk", answer: "Root disk has 18 GB free."),
            ]
            let completed = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(completed)
            #expect(actions.spoken.map(\.0) == ["Root disk has 18 GB free."])
            #expect(!bridge.isConsultActive)
        }

        // Case B: multiline correction ("Check disk\nInclude /var") coalesced with another message
        // ("Check billing\n\nCheck disk\nInclude /var") reconciles AND completes in LiveDelegationBridge.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            var heldQueue = GatewayHeldQueue<String>()
            actions.onSubmit = { _, _ in .started(turnID: "live-pred-ml") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-ml-1",
                                  arguments: .object(["request": .string("Inspect host")]), actions: actions)
            actions.snapshot.liveTurnID = "live-pred-ml"
            actions.snapshot.liveUserText = "Inspect host"

            let token = UUID()
            let multilineSteer = "Check disk\nInclude /var"
            actions.onRedirect = { _, _, _ in .redirected(token: token, successorID: nil) }
            bridge.handleToolCall(name: "steer_hermes", callID: "call-ml-steer",
                                  arguments: .object(["message": .string(multilineSteer)]), actions: actions)
            heldQueue.hold(multilineSteer, item: multilineSteer, isTextOnly: true, after: 9, voiceRedirectToken: token)
            actions.snapshot.redirectResolutions[token] = .heldByHermes
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)

            let droppedOpt = heldQueue.attached(head: nil)
            let dropped = try #require(droppedOpt)
            let coalesced = "Check billing\n\nCheck  disk\nInclude /var"
            let stored: [SessionMessage] = [
                SessionMessage(id: 10, role: "user", content: .text("Inspect host")),
                SessionMessage(id: 11, role: "assistant", content: .text("Predecessor.")),
                SessionMessage(id: 12, role: "user", content: .text(coalesced)),
                SessionMessage(id: 13, role: "assistant", content: .text("Disk and /var look healthy.")),
            ]
            let reconciled = dropped.reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns == [token: "tm13"])

            actions.snapshot.liveTurnID = nil
            actions.snapshot.promotedHeldTurns.merge(reconciled.promotedStoredTurns) { _, new in new }
            actions.snapshot.settledTurns = [
                .init(id: "tm11", userText: "Inspect host", answer: "Predecessor."),
                .init(id: "tm13", userText: coalesced, answer: "Disk and /var look healthy."),
            ]
            let completed = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(completed)
            #expect(actions.spoken.map(\.0) == ["Disk and /var look healthy."])
            #expect(!bridge.isConsultActive)
        }

        // Case C: defense-in-depth — even if a positively promoted owned turn settles with
        // gateway-rewritten user text that fails ownsTurn, the bridge terminates safely instead of
        // stranding consultActive forever.
        do {
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            actions.onSubmit = { _, _ in .started(turnID: "live-rewritten") }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-rw-1",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = nil
            actions.snapshot.settledTurns = [
                .init(id: "live-rewritten", userText: "[gateway rewritten prompt]", answer: "Done."),
            ]
            let completed = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(completed)
            #expect(!bridge.isConsultActive)
            #expect(actions.notes.contains { $0.0.contains("did not match") })
        }
    }

    @Test func attachResumeGatesHeldPromotionAgainstInflightAndQueuedHeadForCancelSteerAndOfflineFinish() throws {
        // Production coordinator harness mirroring ConversationModel.attachGatewayChat + applyCatchUp
        // + NextTurnHold + releaseNextTurn + beginRemoteTurn + ExecutionFence directly (decoding
        // real session.resume JSON and EventReplay streams, never substituting local arrays for
        // replay or execution generation selection).
        struct CoordinatorHarness {
            static let turnEvents: Set<String> = [
                "message.start", "message.delta", "message.interim", "reasoning.delta", "reasoning.available",
                "tool.start", "subagent.start",
            ]

            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var promotedHeldTurns: [UUID: String] = [:]
            var withdrawnHeldTokens: Set<UUID> = []
            var control = VoiceTurnControl()
            var executionFence = ExecutionFence()
            var nextTurn = NextTurnHold<GatewayEvent>()
            var replayCursor = ReplayCursor()
            var liveTurnID: String?
            var liveIsFinished = false
            var isFinishing = false
            var isRemoteTurn = false
            var nextRemoteIDs: [String] = []
            var stoppedCommands: [(turnID: String, generation: Int?)] = []
            var dispatchedRedirects: [(turnID: String, generation: Int?, token: UUID, text: String)] = []
            var droppedRedirects: [UUID] = []
            var droppedBatches: [GatewayHeldQueue<String>.Dropped] = []
            var pendingAttachPromotion: VoiceHeldTurnCoordinator.PendingAttachPromotion<String>?
            var gatewayQueueUncertain = false

            var stoppedTurns: [String] { stoppedCommands.map(\.turnID) }
            var turnHasEnded: Bool { liveIsFinished || (liveTurnID == nil && isFinishing) }

            mutating func holdVoiceAsk(_ text: String, token: UUID, after: Int? = 10, isTextOnly: Bool = true) {
                gatewayHeld.hold(text, item: text, isTextOnly: isTextOnly, after: after, voiceRedirectToken: token)
                expectedFromGateway.append(ExpectedGatewayTurn(text: text, kind: .fromQueue, voiceRedirectToken: token))
            }

            mutating func applyRemoteVoiceControl(liveID: String?, promotedTokensForLive: [UUID]) {
                let remoteControl = control.beginRemoteTurn(
                    liveID: liveID,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: promotedTokensForLive
                )
                droppedRedirects.append(contentsOf: remoteControl.droppedRedirects)
                if remoteControl.shouldStopImmediately, let id = liveID, !liveIsFinished {
                    stoppedCommands.append((id, executionFence.generation(for: id)))
                } else if let id = liveID, !liveIsFinished {
                    for deferred in remoteControl.redirectsToDispatch {
                        dispatchedRedirects.append((id, executionFence.generation(for: id), deferred.token, deferred.text))
                    }
                }
            }

            mutating func beginRemoteTurn(
                newLiveID: String,
                promoteExpected: Bool,
                executionGeneration: Int? = nil
            ) {
                liveTurnID = newLiveID
                liveIsFinished = false
                let canConsumePending = VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(
                    pendingAttachPromotion,
                    for: executionGeneration
                )
                let effectiveGeneration = executionGeneration
                    ?? (canConsumePending ? pendingAttachPromotion?.executionGeneration : nil)
                let promoted: VoiceHeldTurnCoordinator.PromotedExpectedResult
                if canConsumePending, let pending = pendingAttachPromotion {
                    pendingAttachPromotion = nil
                    promoted = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
                        pending,
                        into: liveTurnID,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    )
                } else {
                    promoted = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                        liveTurnID: liveTurnID,
                        promoteExpected: promoteExpected && (pendingAttachPromotion == nil || canConsumePending),
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    )
                }
                if let effectiveGeneration {
                    executionFence.resumed(effectiveGeneration, turn: liveTurnID)
                }
                isRemoteTurn = true
                applyRemoteVoiceControl(liveID: liveTurnID, promotedTokensForLive: promoted.promotedTokens)
            }

            mutating func applyPendingAttachPromotionIfLive() {
                guard let id = liveTurnID, !turnHasEnded, let pending = pendingAttachPromotion else { return }
                pendingAttachPromotion = nil
                let promoted = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
                    pending,
                    into: id,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                )
                if let generation = pending.executionGeneration {
                    executionFence.promoted(generation, turn: id)
                }
                applyRemoteVoiceControl(liveID: id, promotedTokensForLive: promoted.promotedTokens)
            }

            mutating func receive(_ event: GatewayEvent) {
                guard replayCursor.admit(event) else { return }
                if nextTurn.holds(event, startsTurn: Self.turnEvents.contains(event.type), turnEnded: turnHasEnded) {
                    releaseNextTurn()
                    return
                }
                applyTurnEvent(event)
            }

            mutating func applyCatchUp(_ replay: EventReplay?, held: [GatewayEvent]) {
                if let replay, replay.truncated { replayCursor.rejoin(after: replay) }
                for event in (replay?.events ?? []) + held { receive(event) }
                if let replay, replay.truncated { replayCursor.settle(after: replay) }
            }

            mutating func applyTurnEvent(_ event: GatewayEvent) {
                if liveTurnID == nil {
                    guard Self.turnEvents.contains(event.type), !isFinishing else { return }
                    let nextID = nextRemoteIDs.isEmpty ? "live-remote-\(UUID().uuidString)" : nextRemoteIDs.removeFirst()
                    beginRemoteTurn(
                        newLiveID: nextID,
                        promoteExpected: !gatewayQueueUncertain,
                        executionGeneration: event.executionGeneration
                    )
                }
                if Self.turnEvents.contains(event.type) || event.type == "message.complete" {
                    executionFence.event(event.executionGeneration, turn: liveTurnID)
                }
                if event.type == "message.complete" {
                    liveIsFinished = true
                } else if event.type == "session.info", event.payload["running"]?.boolValue == false {
                    // Matches ConversationModel.settle(): marks isFinishing while finishBotTurn fetches
                    // stored rows, so subsequent next-turn events wait in NextTurnHold until handover.
                    isFinishing = true
                }
            }

            mutating func completeFinishBotTurn() {
                liveTurnID = nil
                liveIsFinished = false
                isFinishing = false
                isRemoteTurn = false
                droppedRedirects.append(contentsOf: control.clearLiveTurn())
                releaseNextTurn()
            }

            mutating func releaseNextTurn() {
                guard liveTurnID == nil, !isFinishing else { return }
                if nextTurn.isHolding {
                    let held = nextTurn.release()
                    for event in held {
                        if nextTurn.holds(event, startsTurn: Self.turnEvents.contains(event.type), turnEnded: turnHasEnded) {
                            continue
                        }
                        applyTurnEvent(event)
                    }
                }
                if liveTurnID == nil, let pending = pendingAttachPromotion {
                    let nextID = nextRemoteIDs.isEmpty ? "live-pending-\(UUID().uuidString)" : nextRemoteIDs.removeFirst()
                    beginRemoteTurn(
                        newLiveID: nextID,
                        promoteExpected: true,
                        executionGeneration: pending.executionGeneration
                    )
                }
            }

            mutating func readRemoteTurn(requestedTurnID: String? = nil, snapshot: JSONValue) {
                guard let turnID = requestedTurnID ?? liveTurnID else { return }
                if snapshot["running"]?.boolValue == false,
                   liveTurnID == turnID,
                   !liveIsFinished,
                   !isFinishing,
                   !turnHasEnded,
                   let stale = pendingAttachPromotion {
                    pendingAttachPromotion = nil
                    droppedBatches.append(stale.toDropped())
                }
                guard VoiceHeldTurnCoordinator.shouldApplyRemoteTurnRead(
                    requestedTurnID: turnID,
                    currentLiveTurnID: liveTurnID,
                    liveIsFinished: liveIsFinished,
                    isFinishing: isFinishing,
                    turnHasEnded: turnHasEnded,
                    snapshotRunning: snapshot["running"]?.boolValue,
                    snapshotGeneration: snapshot["execution_generation"]?.truncatedIntValue,
                    turnGeneration: executionFence.generation(for: turnID)
                ) else { return }
                let runningPrompt = GatewayQueue.runningPrompt(in: snapshot)
                let rawQueuedPrompts = GatewayQueue.queuedPrompts(in: snapshot)
                var promotedPendingAttach = false
                if pendingAttachPromotion != nil {
                    switch VoiceHeldTurnCoordinator.reconcilePendingAttachPromotionOnRead(
                        pending: &pendingAttachPromotion,
                        liveTurnID: turnID,
                        inflightUser: runningPrompt,
                        rawQueuedPrompts: rawQueuedPrompts,
                        snapshotGeneration: snapshot["execution_generation"]?.truncatedIntValue,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    ) {
                    case .promoted(let promoted):
                        promotedPendingAttach = true
                        if let generation = snapshot["execution_generation"]?.truncatedIntValue {
                            executionFence.resumed(generation, turn: turnID)
                        }
                        applyRemoteVoiceControl(liveID: turnID, promotedTokensForLive: promoted.promotedTokens)
                    case .dropped(let dropped):
                        droppedBatches.append(dropped)
                    case .preserved:
                        break
                    }
                }
                guard !promotedPendingAttach, gatewayQueueUncertain else { return }
                let hasQueueInfo = GatewayQueue.hasQueueInfo(in: snapshot)
                let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: snapshot)
                let displayPrompts = rawQueuedPrompts.map { $0.isEmpty ? "Photo" : $0 }
                switch VoiceHeldTurnCoordinator.reconcileRemoteTurnRead(
                    liveTurnID: turnID,
                    inflightUser: runningPrompt,
                    rawQueuedHead: rawQueuedPrompts.first,
                    displayHead: displayPrompts.first,
                    rawQueuedPrompts: rawQueuedPrompts,
                    displayPrompts: displayPrompts,
                    usesAuthorityPending: usesAuthorityPending,
                    hasQueueInfo: hasQueueInfo,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                ) {
                case .promoted(let promoted, let keepQueueUncertain, let skippedDropped):
                    gatewayQueueUncertain = keepQueueUncertain
                    if let skippedDropped { droppedBatches.append(skippedDropped) }
                    if let generation = snapshot["execution_generation"]?.truncatedIntValue {
                        executionFence.resumed(generation, turn: turnID)
                    }
                    applyRemoteVoiceControl(liveID: turnID, promotedTokensForLive: promoted.promotedTokens)
                case .reconciled(let attached):
                    gatewayQueueUncertain = false
                    if let d = attached.dropped { droppedBatches.append(d) }
                case .preservedUncertain:
                    break
                }
            }

            mutating func finishLiveTurn() {
                liveTurnID = nil
                liveIsFinished = false
                isRemoteTurn = false
                droppedRedirects.append(contentsOf: control.clearLiveTurn())
                releaseNextTurn()
            }

            @discardableResult
            mutating func attachResume(snapshot: JSONValue, nextLiveID: String) -> VoiceHeldTurnCoordinator.AttachPlan {
                let running = snapshot["running"]?.boolValue ?? false
                let runningPrompt = running ? GatewayQueue.runningPrompt(in: snapshot) : nil
                let rawQueuedPrompts = GatewayQueue.queuedPrompts(in: snapshot)
                let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: snapshot)
                let rawQueuedHead = rawQueuedPrompts.first
                let displayPrompts = rawQueuedPrompts.map { $0.isEmpty ? "Photo" : $0 }
                let displayHead = displayPrompts.first
                let resumedGeneration = snapshot["execution_generation"]?.truncatedIntValue
                let plan = VoiceHeldTurnCoordinator.planAttach(
                    running: running,
                    hasLive: liveTurnID != nil,
                    inflightUser: runningPrompt,
                    rawQueuedHead: rawQueuedHead,
                    rawQueuedPrompts: rawQueuedPrompts,
                    gatewayHeld: gatewayHeld
                )
                switch plan {
                case .promoteAndBeginRemoteThenReconcile:
                    if let skipped = VoiceHeldTurnCoordinator.dropSkippedBeforePromotion(
                        inflightUser: runningPrompt,
                        rawQueuedHead: rawQueuedHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    ) {
                        droppedBatches.append(skipped)
                    }
                    beginRemoteTurn(newLiveID: nextLiveID, promoteExpected: true, executionGeneration: resumedGeneration)
                    let q = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                        rawHead: rawQueuedHead,
                        displayHead: displayHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        displayPrompts: displayPrompts,
                        usesAuthorityPending: usesAuthorityPending,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    )
                    if let d = q.dropped { droppedBatches.append(d) }
                    gatewayQueueUncertain = false
                case .reconcileThenBeginRemoteWithoutPromotion:
                    let q = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                        rawHead: rawQueuedHead,
                        displayHead: displayHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        displayPrompts: displayPrompts,
                        usesAuthorityPending: usesAuthorityPending,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    )
                    if let d = q.dropped { droppedBatches.append(d) }
                    gatewayQueueUncertain = false
                    beginRemoteTurn(newLiveID: nextLiveID, promoteExpected: false, executionGeneration: resumedGeneration)
                case .preserveProvenHeadOnLiveAttach:
                    if let stale = pendingAttachPromotion {
                        pendingAttachPromotion = nil
                        droppedBatches.append(stale.toDropped())
                    }
                    if let skipped = VoiceHeldTurnCoordinator.dropSkippedBeforePromotion(
                        inflightUser: runningPrompt,
                        rawQueuedHead: rawQueuedHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    ) {
                        droppedBatches.append(skipped)
                    }
                    pendingAttachPromotion = VoiceHeldTurnCoordinator.reserveProvenHeadForLiveAttach(
                        executionGeneration: resumedGeneration,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    )
                    let q = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                        rawHead: rawQueuedHead,
                        displayHead: displayHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        displayPrompts: displayPrompts,
                        usesAuthorityPending: usesAuthorityPending,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    )
                    if let d = q.dropped { droppedBatches.append(d) }
                    gatewayQueueUncertain = false
                case .reconcileOnly:
                    if !running, let stale = pendingAttachPromotion {
                        pendingAttachPromotion = nil
                        droppedBatches.append(stale.toDropped())
                    }
                    let q = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                        rawHead: rawQueuedHead,
                        displayHead: displayHead,
                        rawQueuedPrompts: rawQueuedPrompts,
                        displayPrompts: displayPrompts,
                        usesAuthorityPending: usesAuthorityPending,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway
                    )
                    if let d = q.dropped { droppedBatches.append(d) }
                    gatewayQueueUncertain = VoiceHeldTurnCoordinator.keepsQueueUncertainAfterAttach(
                        plan: .reconcileOnly,
                        running: running,
                        hasLive: liveTurnID != nil,
                        hasHeld: !gatewayHeld.isEmpty
                    )
                }
                if running {
                    executionFence.resumed(resumedGeneration, turn: liveTurnID)
                }
                return plan
            }
        }

        // (a) Cancelled held voice ask with live == nil (e.g. after .queuedOnGateway):
        // Resume reports another task running and our voice ask still queued -> MUST NOT consume
        // token or stop the unrelated task. Once the unrelated task ends and our ask actually
        // promotes (tested via both resume and live admission), Stop targets our ask alone.
        for promoteViaResume in [true, false] {
            var h = CoordinatorHarness()
            let heldToken = UUID()
            h.holdVoiceAsk("Check disk", token: heldToken)
            _ = h.control.markHeldTokenCancelled(heldToken)

            let resumeOtherRunning: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Summarize quarterly report"), "assistant": .string("")]),
                "queued": .object(["user": .string("Check disk")]),
            ])
            let plan1 = h.attachResume(snapshot: resumeOtherRunning, nextLiveID: "live-other-task")
            #expect(plan1 == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldToken])
            #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [heldToken])
            #expect(h.control.cancelledHeldTokens == [heldToken])
            #expect(!h.control.canControl(
                turnID: "live-other-task",
                currentLiveTurnID: h.liveTurnID,
                isRemoteTurn: h.isRemoteTurn,
                promotedVoiceTurnIDs: Set(h.promotedHeldTurns.values)
            ))

            // Unrelated task finishes; now our held ask actually starts.
            h.finishLiveTurn()
            if promoteViaResume {
                let resumeOwnRunning: JSONValue = .object([
                    "running": .bool(true),
                    "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                ])
                let plan2 = h.attachResume(snapshot: resumeOwnRunning, nextLiveID: "live-own-promoted")
                #expect(plan2 == .promoteAndBeginRemoteThenReconcile)
            } else {
                h.beginRemoteTurn(newLiveID: "live-own-promoted", promoteExpected: true)
            }
            #expect(h.promotedHeldTurns == [heldToken: "live-own-promoted"])
            #expect(h.stoppedTurns == ["live-own-promoted"])
            #expect(h.gatewayHeld.isEmpty)
            #expect(h.expectedFromGateway.isEmpty)
            #expect(h.control.cancelledHeldTokens.isEmpty)
            #expect(h.droppedBatches.isEmpty)
        }

        // (b) Steered held voice ask with live == nil:
        // Resume reports another task running and our ask queued in `pending` -> MUST NOT consume
        // token or redirect the unrelated task; after the unrelated task finishes and our ask
        // promotes, the carried steer dispatches onto our ask alone.
        do {
            var h = CoordinatorHarness()
            _ = h.control.beginSubmit(turnID: "live-prov-qog", requiresGatewayReceipt: true)
            let steerToken = UUID()
            let steerDecision = h.control.requestRedirect(
                turnID: "live-prov-qog",
                token: steerToken,
                text: "Include /var only",
                aside: .live,
                delegationID: "del-qog",
                currentLiveTurnID: "live-prov-qog",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: [],
                isWorking: true,
                isStopping: false,
                waitsForChat: false
            )
            #expect(steerDecision == .deferUntilConfirmed)
            let heldToken = UUID()
            let repurpose = h.control.repurposeProvisional(turnID: "live-prov-qog", heldToken: heldToken)
            #expect(repurpose.carriedRedirects.map(\.token) == [steerToken])
            h.holdVoiceAsk("Check disk", token: heldToken)

            let resumeOtherRunning: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Summarize quarterly report"), "assistant": .string("")]),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Summarize quarterly report")]),
                    .object(["status": .string("queued"), "text": .string("Check disk")]),
                ]),
            ])
            let plan1 = h.attachResume(snapshot: resumeOtherRunning, nextLiveID: "live-other-steer")
            #expect(plan1 == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldToken])

            h.finishLiveTurn()
            let resumeOwnRunning: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Check disk")]),
                ]),
            ])
            let plan2 = h.attachResume(snapshot: resumeOwnRunning, nextLiveID: "live-own-steered")
            #expect(plan2 == .promoteAndBeginRemoteThenReconcile)
            #expect(h.promotedHeldTurns == [heldToken: "live-own-steered"])
            #expect(h.dispatchedRedirects.count == 1)
            #expect(h.dispatchedRedirects[0].turnID == "live-own-steered")
            #expect(h.dispatchedRedirects[0].token == steerToken)
            #expect(h.dispatchedRedirects[0].text == "Include /var only")
            #expect(h.control.canControl(
                turnID: "live-own-steered",
                currentLiveTurnID: h.liveTurnID,
                isRemoteTurn: h.isRemoteTurn,
                promotedVoiceTurnIDs: Set(h.promotedHeldTurns.values)
            ))
        }

        // (c) Held voice ask (Cancel AND Steer) already finished offline while ANOTHER task is now
        // running (`queued == nil`, `inflight.user == "Another task"`): MUST NOT stop or redirect
        // "Another task"; reconciles dropped held ask cleanly against stored messages instead.
        for isSteer in [false, true] {
            var h = CoordinatorHarness()
            let heldToken = UUID()
            var steerToken: UUID?
            if isSteer {
                _ = h.control.beginSubmit(turnID: "live-prov-off", requiresGatewayReceipt: true)
                let tok = UUID()
                steerToken = tok
                _ = h.control.requestRedirect(
                    turnID: "live-prov-off", token: tok, text: "Include /var", aside: .live,
                    delegationID: "del-off", currentLiveTurnID: "live-prov-off", isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                _ = h.control.repurposeProvisional(turnID: "live-prov-off", heldToken: heldToken)
            } else {
                _ = h.control.markHeldTokenCancelled(heldToken)
            }
            h.holdVoiceAsk("Check disk", token: heldToken, after: 10)

            let resumeAnotherRunning: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Run nightly deploy"), "assistant": .string("")]),
            ])
            let plan = h.attachResume(snapshot: resumeAnotherRunning, nextLiveID: "live-nightly-deploy")
            #expect(plan == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.gatewayHeld.isEmpty)
            #expect(h.expectedFromGateway.isEmpty)
            #expect(h.droppedBatches.count == 1)

            // Reconciling dropped batch against stored transcript settles the offline-finished ask
            // and cleans up the cancelled/carried token without touching "Run nightly deploy".
            let stored: [SessionMessage] = [
                SessionMessage(id: 11, role: "user", content: .text("Earlier turn")),
                SessionMessage(id: 12, role: "assistant", content: .text("Done.")),
                SessionMessage(id: 13, role: "user", content: .text("Check disk")),
                SessionMessage(id: 14, role: "assistant", content: .text("Disk has 20 GB free.")),
            ]
            let reconciled = h.droppedBatches[0].reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns == [heldToken: "tm14"])
            let withdrawnDropped = h.control.withdrawHeldToken(heldToken)
            if let steerToken {
                #expect(withdrawnDropped == [steerToken])
            } else {
                #expect(h.control.cancelledHeldTokens.isEmpty)
            }
        }

        // (d) Duplicate same-text queued copy AND missing inflight on legacy gateway both refuse
        // to promote onto the running turn.
        do {
            var h = CoordinatorHarness()
            let token = UUID()
            h.holdVoiceAsk("Check disk", token: token)
            _ = h.control.markHeldTokenCancelled(token)

            let sameTextStillQueued: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                "queued": .object(["user": .string("Check disk")]),
            ])
            let planSame = h.attachResume(snapshot: sameTextStillQueued, nextLiveID: "live-other-same")
            #expect(planSame == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [token])

            var hLegacy = CoordinatorHarness()
            let legacyToken = UUID()
            hLegacy.holdVoiceAsk("Check disk", token: legacyToken)
            _ = hLegacy.control.markHeldTokenCancelled(legacyToken)
            let legacyNoInflight: JSONValue = .object(["running": .bool(true)])
            let planLegacy = hLegacy.attachResume(snapshot: legacyNoInflight, nextLiveID: "live-legacy-unknown")
            #expect(planLegacy == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(hLegacy.stoppedTurns.isEmpty)
            #expect(hLegacy.droppedBatches.count == 1)
        }

        // (e) Offline-finished held ask A (Cancel AND Steer) when resume shows B running AND a
        // DIFFERENT prompt C queued (`rawQueuedHead = "Deploy docs"`): attached(head: C) MUST drop
        // stale A from gatewayHeld and expectedFromGateway and adopt C with token == nil, so when B
        // finishes and C's first event calls beginRemoteTurn(), C receives ZERO stop and ZERO redirect.
        for isSteer in [false, true] {
            var h = CoordinatorHarness()
            let heldTokenA = UUID()
            var steerTokenA: UUID?
            if isSteer {
                _ = h.control.beginSubmit(turnID: "live-prov-a", requiresGatewayReceipt: true)
                let tok = UUID()
                steerTokenA = tok
                _ = h.control.requestRedirect(
                    turnID: "live-prov-a", token: tok, text: "Only /var", aside: .live,
                    delegationID: "del-a", currentLiveTurnID: "live-prov-a", isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                _ = h.control.repurposeProvisional(turnID: "live-prov-a", heldToken: heldTokenA)
            } else {
                _ = h.control.markHeldTokenCancelled(heldTokenA)
            }
            h.holdVoiceAsk("Check disk", token: heldTokenA, after: 10)

            let resumeBRunningCQueued: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Run nightly deploy"), "assistant": .string("")]),
                "queued": .object(["user": .string("Deploy docs")]),
            ])
            let plan = h.attachResume(snapshot: resumeBRunningCQueued, nextLiveID: "live-B")
            #expect(plan == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.droppedBatches.count == 1)
            #expect(h.droppedBatches[0].entries.map(\.voiceRedirectToken) == [heldTokenA])
            #expect(h.gatewayHeld.lines == ["Deploy docs"])
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [nil])
            #expect(h.expectedFromGateway.map(\.text) == ["Deploy docs"])
            #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [nil])

            // B finishes and C's first event calls beginRemoteTurn(promoteExpected: true) BEFORE
            // giveBackDropped's async stored fetch even completes -> C MUST NOT be stopped/steered!
            h.finishLiveTurn()
            h.beginRemoteTurn(newLiveID: "live-C", promoteExpected: true)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.gatewayHeld.isEmpty)
            #expect(h.expectedFromGateway.isEmpty)

            // Stored-history reconciliation settles A cleanly and withdraws A's token.
            let stored: [SessionMessage] = [
                SessionMessage(id: 11, role: "user", content: .text("Earlier turn")),
                SessionMessage(id: 12, role: "assistant", content: .text("Ok.")),
                SessionMessage(id: 13, role: "user", content: .text("Check disk")),
                SessionMessage(id: 14, role: "assistant", content: .text("Disk ok.")),
            ]
            let reconciled = h.droppedBatches[0].reconcile(stored: stored)
            #expect(reconciled.promotedStoredTurns == [heldTokenA: "tm14"])
            let droppedSteers = h.control.withdrawHeldToken(heldTokenA)
            if let steerTokenA {
                #expect(droppedSteers == [steerTokenA])
            } else {
                #expect(h.control.cancelledHeldTokens.isEmpty)
            }
        }

        // (f) Uncertain queue on event/approval start (`gatewayQueueUncertain == true`): defers
        // voice control until readRemoteTurn identifies the running prompt — never stops/redirects C,
        // drops stale A only when the snapshot explicitly reports an empty queue (`"queued": null`),
        // preserves A on queue-less legacy `session.activate`, and DOES stop/redirect A when A matches.
        for runningIsA in [false, true] {
            var h = CoordinatorHarness()
            let heldToken = UUID()
            h.holdVoiceAsk("Check disk", token: heldToken, after: 10)
            _ = h.control.markHeldTokenCancelled(heldToken)
            h.gatewayQueueUncertain = true

            // Event or approval arrives before session.resume reconciled the queue.
            h.beginRemoteTurn(newLiveID: runningIsA ? "live-uncertain-A" : "live-uncertain-C",
                              promoteExpected: !h.gatewayQueueUncertain)
            #expect(h.stoppedTurns.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)

            let readSnapshot: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string(runningIsA ? "Check disk" : "Deploy docs"), "assistant": .string("")]),
                "queued": .null,
            ])
            h.readRemoteTurn(snapshot: readSnapshot)
            if runningIsA {
                #expect(h.stoppedTurns == ["live-uncertain-A"])
                #expect(h.promotedHeldTurns == [heldToken: "live-uncertain-A"])
                #expect(h.droppedBatches.isEmpty)
                #expect(!h.gatewayQueueUncertain)
            } else {
                #expect(h.stoppedTurns.isEmpty)
                #expect(h.promotedHeldTurns.isEmpty)
                #expect(h.droppedBatches.count == 1)
                #expect(h.gatewayHeld.isEmpty)
                #expect(!h.gatewayQueueUncertain)
            }
        }

        // (g) Multi-envelope advancement: local held has [[A], [B]], resume reports head == B ->
        // drops ONLY A for stored reconciliation and keeps B (with its token) intact.
        do {
            var h = CoordinatorHarness()
            let tokA = UUID()
            let tokB = UUID()
            h.holdVoiceAsk("First photo task", token: tokA, after: 10, isTextOnly: false)
            h.holdVoiceAsk("Second check disk", token: tokB, after: 10, isTextOnly: false)
            let resumeHeadB: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Other running"), "assistant": .string("")]),
                "queued": .object(["user": .string("Second check disk")]),
            ])
            let plan = h.attachResume(snapshot: resumeHeadB, nextLiveID: "live-other-adv")
            #expect(plan == .reconcileThenBeginRemoteWithoutPromotion)
            #expect(h.droppedBatches.count == 1)
            #expect(h.droppedBatches[0].entries.map(\.voiceRedirectToken) == [tokA])
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [tokB])
            #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [tokB])
        }

        // (h) Authority `session.resume` WITHOUT `inflight` (`pending: [{status: started, ...}]`
        // and `execution_generation: 42`): disconnect while unrelated predecessor stays `live`
        // locally (`hasLive == true`, seeded at gen 41). User cancels (and hangs up via
        // `TalkSession.end()` / `bridge.reset()`) or steers held ask; predecessor finishes & ask
        // starts remotely at generation 42 during disconnect. MUST identify running ask from
        // authority `pending`, preserve proven head across replay (zero drop/withdrawal!), AND send
        // outgoing `execution_generation == 42` through production `ExecutionFence` on BOTH
        // non-truncated replay and truncated replay (`snapshot_required`).
        for replaySettlesPredecessor in [true, false] {
            for isSteer in [false, true] {
                var h = CoordinatorHarness()
                let heldToken = UUID()
                var steerToken: UUID?
                // Predecessor stays live locally with generation 41 already stamped on ExecutionFence.
                h.liveTurnID = "live-predecessor"
                h.isRemoteTurn = true
                h.executionFence.event(41, turn: "live-predecessor")
                if isSteer {
                    _ = h.control.beginSubmit(turnID: "live-prov-dc", requiresGatewayReceipt: true)
                    let tok = UUID()
                    steerToken = tok
                    _ = h.control.requestRedirect(
                        turnID: "live-prov-dc", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-dc", currentLiveTurnID: "live-prov-dc", isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    _ = h.control.repurposeProvisional(turnID: "live-prov-dc", heldToken: heldToken)
                } else {
                    var bridge = LiveDelegationBridge()
                    let actions = FakeActions()
                    actions.onMarkHeldTokenCancelled = { token in
                        _ = h.control.markHeldTokenCancelled(token)
                    }
                    actions.onSubmit = { _, _ in .started(turnID: "live-prov-hangup") }
                    bridge.handleToolCall(name: "ask_hermes", callID: "call-h-ask",
                                          arguments: .object(["request": .string("Check disk")]), actions: actions)
                    actions.snapshot.repurposedProvisionalTurns["live-prov-hangup"] = .init(
                        heldToken: heldToken, isRemoteTurn: true, text: "Check disk"
                    )
                    bridge.handleToolCall(name: "cancel_hermes", callID: "call-h-cancel", arguments: nil, actions: actions)
                    // Simulate TalkSession.end() hang-up before reconnect/promotion.
                    bridge.reset()
                    #expect(h.control.cancelledHeldTokens == [heldToken])
                }
                h.holdVoiceAsk("Check disk", token: heldToken, after: 10)

                // Socket reconnects with real authority payload: NO `inflight`, only `pending`!
                h.gatewayQueueUncertain = true
                let authorityResumeWithoutInflight: JSONValue = .object([
                    "running": .bool(true),
                    "execution_generation": .number(42),
                    "pending": .array([
                        .object([
                            "status": .string("started"),
                            "text": .string("Check disk"),
                            "steering": .bool(false),
                        ]),
                    ]),
                ])
                #expect(InflightTurn(snapshot: authorityResumeWithoutInflight) == nil)
                #expect(GatewayQueue.runningPrompt(in: authorityResumeWithoutInflight) == "Check disk")
                let plan = h.attachResume(snapshot: authorityResumeWithoutInflight, nextLiveID: "unused-when-has-live")
                #expect(plan == .preserveProvenHeadOnLiveAttach)
                // Ordinary ExecutionFence.resumed(42, turn: "live-predecessor") MUST NOT overwrite 41 yet.
                #expect(h.executionFence.generation(for: "live-predecessor") == 41)
                // Head was reserved, NOT dropped -> giveBackDropped NEVER withdraws heldToken!
                #expect(h.droppedBatches.isEmpty)
                #expect(h.gatewayHeld.isEmpty)
                #expect(h.expectedFromGateway.isEmpty)
                #expect(h.pendingAttachPromotion?.promotedTokens == [heldToken])
                #expect(h.pendingAttachPromotion?.executionGeneration == 42)

                if replaySettlesPredecessor {
                    // Actual EventReplay matching Hermes wire order: predecessor completes (gen 41),
                    // idle notice starts finishBotTurn (isFinishing = true), successor message.start
                    // (gen 42) is held by NextTurnHold until finishBotTurn hands over via releaseNextTurn.
                    h.nextRemoteIDs = ["live-ask-after-replay"]
                    let replay = try #require(EventReplay(
                        .object([
                            "replay_epoch": .string("ep-1"),
                            "latest_seq": .number(12),
                            "events": .array([
                                .object(["type": .string("message.complete"), "seq": .number(10), "execution_generation": .number(41), "payload": .object([:])]),
                                .object(["type": .string("session.info"), "seq": .number(11), "execution_generation": .number(41), "payload": .object(["running": .bool(false)])]),
                                .object(["type": .string("message.start"), "seq": .number(12), "execution_generation": .number(42), "payload": .object([:])]),
                            ]),
                        ]),
                        runtime: "rt-1",
                        sentEpoch: "ep-1"
                    ))
                    h.applyCatchUp(replay, held: [])
                    #expect(h.nextTurn.isHolding)
                    h.completeFinishBotTurn()
                    let expectedID = "live-ask-after-replay"
                    #expect(h.promotedHeldTurns == [heldToken: expectedID])
                    #expect(h.executionFence.generation(for: expectedID) == 42)
                    if let steerToken {
                        #expect(h.stoppedCommands.isEmpty)
                        #expect(h.dispatchedRedirects.count == 1)
                        #expect(h.dispatchedRedirects[0].turnID == expectedID)
                        #expect(h.dispatchedRedirects[0].generation == 42)
                        #expect(h.dispatchedRedirects[0].token == steerToken)
                    } else {
                        #expect(h.stoppedCommands.count == 1)
                        #expect(h.stoppedCommands[0].turnID == expectedID)
                        #expect(h.stoppedCommands[0].generation == 42)
                        let wireParams = try GatewaySocket.interruptParams(
                            sessionID: "rt-1", profile: nil, generation: h.stoppedCommands[0].generation, authority: true
                        )
                        #expect(wireParams["execution_generation"] == .number(42))
                        #expect(h.control.cancelledHeldTokens.isEmpty)
                    }
                } else {
                    // Truncated replay (`snapshot_required`, 0 replayed and 0 buffered events):
                    // predecessor never settled, live stays on screen, applyPendingAttachPromotionIfLive
                    // explicitly transitions ExecutionFence from 41 -> 42.
                    let truncatedReplay = try #require(EventReplay(
                        .object([
                            "snapshot_required": .bool(true),
                            "replay_epoch": .string("ep-2"),
                            "latest_seq": .number(1),
                            "events": .array([]),
                        ]),
                        runtime: "rt-1",
                        sentEpoch: "ep-1"
                    ))
                    #expect(truncatedReplay.truncated)
                    h.applyCatchUp(truncatedReplay, held: [])
                    h.applyPendingAttachPromotionIfLive()
                    let expectedID = "live-predecessor"
                    #expect(h.promotedHeldTurns == [heldToken: expectedID])
                    #expect(h.executionFence.generation(for: expectedID) == 42)
                    if let steerToken {
                        #expect(h.stoppedCommands.isEmpty)
                        #expect(h.dispatchedRedirects.count == 1)
                        #expect(h.dispatchedRedirects[0].turnID == expectedID)
                        #expect(h.dispatchedRedirects[0].generation == 42)
                        #expect(h.dispatchedRedirects[0].token == steerToken)
                    } else {
                        #expect(h.stoppedCommands.count == 1)
                        #expect(h.stoppedCommands[0].turnID == expectedID)
                        #expect(h.stoppedCommands[0].generation == 42)
                        let wireParams = try GatewaySocket.interruptParams(
                            sessionID: "rt-1", profile: nil, generation: h.stoppedCommands[0].generation, authority: true
                        )
                        #expect(wireParams["execution_generation"] == .number(42))
                        #expect(h.control.cancelledHeldTokens.isEmpty)
                    }
                }
                #expect(h.pendingAttachPromotion == nil)
            }
        }

        // (h2) Ambiguous authority `pending` with two conflicting `started` entries (no `inflight`):
        // fails safe (`runningPrompt == nil`), does NOT promote, and dispatches ZERO control.
        do {
            var h = CoordinatorHarness()
            let heldToken = UUID()
            h.liveTurnID = "live-predecessor"
            h.isRemoteTurn = true
            h.executionFence.event(41, turn: "live-predecessor")
            _ = h.control.markHeldTokenCancelled(heldToken)
            h.holdVoiceAsk("Check disk", token: heldToken, after: 10)

            let ambiguousResume: JSONValue = .object([
                "running": .bool(true),
                "execution_generation": .number(42),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                    .object(["status": .string("started"), "text": .string("Deploy docs"), "steering": .bool(false)]),
                ]),
            ])
            #expect(GatewayQueue.runningPrompt(in: ambiguousResume) == nil)
            let plan = h.attachResume(snapshot: ambiguousResume, nextLiveID: "unused")
            #expect(plan == .reconcileOnly)
            #expect(h.pendingAttachPromotion == nil)
            #expect(h.stoppedCommands.isEmpty)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.executionFence.generation(for: "live-predecessor") == 41)
        }

        // (i) Predecessor P is live locally (`hasLive == true`) and cancelled/steered voice ask A
        // is in `gatewayHeld`. While offline, P ends and intervening task B starts ahead of A.
        // `session.resume` reports `inflight.user == B` and `queued.user == A`. `.reconcileOnly`
        // keeps `gatewayQueueUncertain == true` through catch-up replay so when replay settles P
        // and drains B's `message.start` via NextTurnHold/releaseNextTurn, B starts with
        // `promoteExpected == false` (ZERO stop/redirect hits B, A stays held). Once B completes
        // and A starts (tested BOTH when readRemoteTurn identifies B first AND when B finishes
        // before readRemoteTurn), Cancel stops A and Steer redirects A with generation 42.
        for readCompletesOnB in [true, false] {
            for isSteer in [false, true] {
                var h = CoordinatorHarness()
                let heldTokenA = UUID()
                var steerTokenA: UUID?
                h.liveTurnID = "live-P"
                h.isRemoteTurn = true
                h.executionFence.event(40, turn: "live-P")
                if isSteer {
                    _ = h.control.beginSubmit(turnID: "live-prov-replay", requiresGatewayReceipt: true)
                    let tok = UUID()
                    steerTokenA = tok
                    _ = h.control.requestRedirect(
                        turnID: "live-prov-replay", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-replay", currentLiveTurnID: "live-prov-replay", isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    _ = h.control.repurposeProvisional(turnID: "live-prov-replay", heldToken: heldTokenA)
                } else {
                    _ = h.control.markHeldTokenCancelled(heldTokenA)
                }
                h.holdVoiceAsk("Check disk", token: heldTokenA, after: 10)

                // Reconnect: resume says B is running ahead of A while P is still live locally.
                h.gatewayQueueUncertain = true
                let resumeBRunningAQueued: JSONValue = .object([
                    "running": .bool(true),
                    "execution_generation": .number(41),
                    "inflight": .object(["user": .string("Another device photo"), "assistant": .string("")]),
                    "queued": .object(["user": .string("Check disk")]),
                ])
                let plan = h.attachResume(snapshot: resumeBRunningAQueued, nextLiveID: "unused")
                #expect(plan == .reconcileOnly)
                #expect(h.gatewayQueueUncertain)
                #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])
                #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [heldTokenA])

                // Actual catch-up replay matching Hermes wire order: P completes (gen 40),
                // P's idle notice starts finishBotTurn (isFinishing = true), B's message.start (gen 41)
                // is held in NextTurnHold -> completeFinishBotTurn drains B via releaseNextTurn.
                h.nextRemoteIDs = ["live-B", "live-A"]
                let replayPToB = try #require(EventReplay(
                    .object([
                        "replay_epoch": .string("ep-1"),
                        "latest_seq": .number(22),
                        "events": .array([
                            .object(["type": .string("message.complete"), "seq": .number(20), "execution_generation": .number(40), "payload": .object([:])]),
                            .object(["type": .string("session.info"), "seq": .number(21), "execution_generation": .number(40), "payload": .object(["running": .bool(false)])]),
                            .object(["type": .string("message.start"), "seq": .number(22), "execution_generation": .number(41), "payload": .object([:])]),
                        ]),
                    ]),
                    runtime: "rt-1",
                    sentEpoch: "ep-1"
                ))
                h.applyCatchUp(replayPToB, held: [])
                #expect(h.nextTurn.isHolding)
                h.completeFinishBotTurn()

                // B is now live, and ZERO stop or redirect touched B! A is still held.
                #expect(h.liveTurnID == "live-B")
                #expect(h.executionFence.generation(for: "live-B") == 41)
                #expect(h.stoppedCommands.isEmpty)
                #expect(h.dispatchedRedirects.isEmpty)
                #expect(h.promotedHeldTurns.isEmpty)
                #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])
                #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [heldTokenA])

                if readCompletesOnB {
                    // readRemoteTurn identifies B with A still queued -> clears uncertainty, keeps A held.
                    h.readRemoteTurn(snapshot: resumeBRunningAQueued)
                    #expect(!h.gatewayQueueUncertain)
                    #expect(h.stoppedCommands.isEmpty)
                    #expect(h.dispatchedRedirects.isEmpty)
                    #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])
                }

                // Now B completes (gen 41) and A starts (gen 42) through real NextTurnHold/releaseNextTurn.
                h.receive(GatewayEvent(type: "message.complete", sessionID: "rt-1", seq: 23, payload: .object([:]), replayEpoch: "ep-1", executionGeneration: 41))
                h.receive(GatewayEvent(type: "session.info", sessionID: "rt-1", seq: 24, payload: .object(["running": .bool(false)]), replayEpoch: "ep-1", executionGeneration: 41))
                h.receive(GatewayEvent(type: "message.start", sessionID: "rt-1", seq: 25, payload: .object([:]), replayEpoch: "ep-1", executionGeneration: 42))
                #expect(h.nextTurn.isHolding)
                h.completeFinishBotTurn()
                #expect(h.liveTurnID == "live-A")

                if !readCompletesOnB {
                    // Fast-B path: uncertainty remained true until A's readRemoteTurn identifies A.
                    #expect(h.stoppedCommands.isEmpty)
                    #expect(h.dispatchedRedirects.isEmpty)
                    h.readRemoteTurn(snapshot: .object([
                        "running": .bool(true),
                        "execution_generation": .number(42),
                        "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                    ]))
                }

                #expect(h.promotedHeldTurns == [heldTokenA: "live-A"])
                #expect(h.executionFence.generation(for: "live-A") == 42)
                if let steerTokenA {
                    #expect(h.stoppedCommands.isEmpty)
                    #expect(h.dispatchedRedirects.count == 1)
                    #expect(h.dispatchedRedirects[0].turnID == "live-A")
                    #expect(h.dispatchedRedirects[0].generation == 42)
                    #expect(h.dispatchedRedirects[0].token == steerTokenA)
                } else {
                    #expect(h.stoppedCommands.count == 1)
                    #expect(h.stoppedCommands[0].turnID == "live-A")
                    #expect(h.stoppedCommands[0].generation == 42)
                    let wireParams = try GatewaySocket.interruptParams(
                        sessionID: "rt-1", profile: nil, generation: h.stoppedCommands[0].generation, authority: true
                    )
                    #expect(wireParams["execution_generation"] == .number(42))
                    #expect(h.control.cancelledHeldTokens.isEmpty)
                }
                #expect(h.gatewayHeld.isEmpty)
                #expect(h.expectedFromGateway.isEmpty)
            }
        }

        // (j) Legacy queue-less `session.activate` for intervening turn B (NO `queued`/`pending`
        // keys): B's read MUST NOT drop held ask A or touch B; once B finishes and A starts,
        // A's queue-less `session.activate` promotes A and dispatches Cancel or Steer ONLY to A.
        for isSteer in [false, true] {
            var h = CoordinatorHarness()
            let heldTokenA = UUID()
            var steerTokenA: UUID?
            h.liveTurnID = "live-P"
            h.isRemoteTurn = true
            if isSteer {
                _ = h.control.beginSubmit(turnID: "live-prov-act", requiresGatewayReceipt: true)
                let tok = UUID()
                steerTokenA = tok
                _ = h.control.requestRedirect(
                    turnID: "live-prov-act", token: tok, text: "Only /var", aside: .live,
                    delegationID: "del-act", currentLiveTurnID: "live-prov-act", isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                _ = h.control.repurposeProvisional(turnID: "live-prov-act", heldToken: heldTokenA)
            } else {
                _ = h.control.markHeldTokenCancelled(heldTokenA)
            }
            h.holdVoiceAsk("Check disk", token: heldTokenA, after: 10)

            // Legacy session.resume reports B running and A queued while P is still live locally.
            h.gatewayQueueUncertain = true
            let legacyResumeBAndA: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Another device photo"), "assistant": .string("")]),
                "queued": .object(["user": .string("Check disk")]),
            ])
            #expect(h.attachResume(snapshot: legacyResumeBAndA, nextLiveID: "unused") == .reconcileOnly)
            #expect(h.gatewayQueueUncertain)

            // P completes and B starts via NextTurnHold -> releaseNextTurn.
            h.nextRemoteIDs = ["live-B", "live-A"]
            h.receive(GatewayEvent(type: "message.complete", sessionID: "rt-1", seq: nil, payload: .object([:])))
            h.receive(GatewayEvent(type: "session.info", sessionID: "rt-1", seq: nil, payload: .object(["running": .bool(false)])))
            h.receive(GatewayEvent(type: "message.start", sessionID: "rt-1", seq: nil, payload: .object([:])))
            #expect(h.nextTurn.isHolding)
            h.completeFinishBotTurn()
            #expect(h.liveTurnID == "live-B")

            // Legacy `session.activate` for B omits `queued` and `pending` completely!
            let legacyActivateB: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Another device photo"), "assistant": .string("")]),
            ])
            #expect(!GatewayQueue.hasQueueInfo(in: legacyActivateB))
            h.readRemoteTurn(requestedTurnID: "live-B", snapshot: legacyActivateB)

            // A is preserved intact, uncertainty stays true, ZERO control hits B.
            #expect(h.gatewayQueueUncertain)
            #expect(h.droppedBatches.isEmpty)
            #expect(h.stoppedCommands.isEmpty)
            #expect(h.dispatchedRedirects.isEmpty)
            #expect(h.promotedHeldTurns.isEmpty)
            #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])
            #expect(h.expectedFromGateway.map(\.voiceRedirectToken) == [heldTokenA])

            // B finishes and A starts.
            h.receive(GatewayEvent(type: "message.complete", sessionID: "rt-1", seq: nil, payload: .object([:])))
            h.receive(GatewayEvent(type: "session.info", sessionID: "rt-1", seq: nil, payload: .object(["running": .bool(false)])))
            h.receive(GatewayEvent(type: "message.start", sessionID: "rt-1", seq: nil, payload: .object([:])))
            h.completeFinishBotTurn()
            #expect(h.liveTurnID == "live-A")

            // A's queue-less `session.activate` identifies A -> promotes and controls ONLY A.
            let legacyActivateA: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
            ])
            h.readRemoteTurn(requestedTurnID: "live-A", snapshot: legacyActivateA)
            #expect(!h.gatewayQueueUncertain)
            #expect(h.promotedHeldTurns == [heldTokenA: "live-A"])
            #expect(h.gatewayHeld.isEmpty)
            #expect(h.expectedFromGateway.isEmpty)
            if let steerTokenA {
                #expect(h.stoppedCommands.isEmpty)
                #expect(h.dispatchedRedirects.count == 1)
                #expect(h.dispatchedRedirects[0].turnID == "live-A")
                #expect(h.dispatchedRedirects[0].token == steerTokenA)
            } else {
                #expect(h.stoppedCommands.count == 1)
                #expect(h.stoppedCommands[0].turnID == "live-A")
                #expect(h.control.cancelledHeldTokens.isEmpty)
            }
        }

        // (k) Late `readRemoteTurn` for B returning A (and/or newer generation 42) while B is
        // finishing/completed (and A's start is buffered in NextTurnHold) OR while B is still at
        // generation 41: MUST NOT consume A's token onto B; once B finishes and NextTurnHold
        // releases A, ONLY A receives Cancel or Steer (with generation 42 on authority).
        for authorityMode in [false, true] {
            for isSteer in [false, true] {
                var h = CoordinatorHarness()
                let heldTokenA = UUID()
                var steerTokenA: UUID?
                h.liveTurnID = "live-B"
                h.isRemoteTurn = true
                if authorityMode { h.executionFence.event(41, turn: "live-B") }
                if isSteer {
                    _ = h.control.beginSubmit(turnID: "live-prov-late", requiresGatewayReceipt: true)
                    let tok = UUID()
                    steerTokenA = tok
                    _ = h.control.requestRedirect(
                        turnID: "live-prov-late", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-late", currentLiveTurnID: "live-prov-late", isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    _ = h.control.repurposeProvisional(turnID: "live-prov-late", heldToken: heldTokenA)
                } else {
                    _ = h.control.markHeldTokenCancelled(heldTokenA)
                }
                h.holdVoiceAsk("Check disk", token: heldTokenA, after: 10)
                h.gatewayQueueUncertain = true
                h.nextRemoteIDs = ["live-A"]

                let snapshotForA: JSONValue = authorityMode
                    ? .object([
                        "running": .bool(true),
                        "execution_generation": .number(42),
                        "pending": .array([
                            .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                        ]),
                    ])
                    : .object([
                        "running": .bool(true),
                        "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                    ])

                if authorityMode {
                    // Even BEFORE B completes, a read returning generation 42 for gen-41 B is rejected!
                    h.readRemoteTurn(requestedTurnID: "live-B", snapshot: snapshotForA)
                    #expect(h.gatewayQueueUncertain)
                    #expect(h.promotedHeldTurns.isEmpty)
                    #expect(h.stoppedCommands.isEmpty)
                    #expect(h.dispatchedRedirects.isEmpty)
                    #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])
                }

                // B completes and enters finishBotTurn (liveTurnID is STILL "live-B" during transcript
                // await!), while A's message.start is buffered in NextTurnHold.
                h.receive(GatewayEvent(type: "message.complete", sessionID: "rt-1", seq: authorityMode ? 30 : nil, payload: .object([:]), replayEpoch: authorityMode ? "ep-1" : nil, executionGeneration: authorityMode ? 41 : nil))
                h.receive(GatewayEvent(type: "session.info", sessionID: "rt-1", seq: authorityMode ? 31 : nil, payload: .object(["running": .bool(false)]), replayEpoch: authorityMode ? "ep-1" : nil, executionGeneration: authorityMode ? 41 : nil))
                h.receive(GatewayEvent(type: "message.start", sessionID: "rt-1", seq: authorityMode ? 32 : nil, payload: .object([:]), replayEpoch: authorityMode ? "ep-1" : nil, executionGeneration: authorityMode ? 42 : nil))
                #expect(h.liveTurnID == "live-B")
                #expect(h.liveIsFinished)
                #expect(h.isFinishing)
                #expect(h.nextTurn.isHolding)

                // Late readRemoteTurn for B arrives now carrying A: MUST be rejected!
                h.readRemoteTurn(requestedTurnID: "live-B", snapshot: snapshotForA)
                #expect(h.gatewayQueueUncertain)
                #expect(h.promotedHeldTurns.isEmpty)
                #expect(h.stoppedCommands.isEmpty)
                #expect(h.dispatchedRedirects.isEmpty)
                #expect(h.gatewayHeld.entries.map(\.voiceRedirectToken) == [heldTokenA])

                // finishBotTurn completes for B -> releaseNextTurn drains A's buffered start.
                h.completeFinishBotTurn()
                #expect(h.liveTurnID == "live-A")
                #expect(h.stoppedCommands.isEmpty)
                #expect(h.dispatchedRedirects.isEmpty)

                // A's own readRemoteTurn returns A -> promotes and controls ONLY A.
                h.readRemoteTurn(requestedTurnID: "live-A", snapshot: snapshotForA)
                #expect(!h.gatewayQueueUncertain)
                #expect(h.promotedHeldTurns == [heldTokenA: "live-A"])
                #expect(h.gatewayHeld.isEmpty)
                if let steerTokenA {
                    #expect(h.stoppedCommands.isEmpty)
                    #expect(h.dispatchedRedirects.count == 1)
                    #expect(h.dispatchedRedirects[0].turnID == "live-A")
                    #expect(h.dispatchedRedirects[0].token == steerTokenA)
                    if authorityMode { #expect(h.dispatchedRedirects[0].generation == 42) }
                } else {
                    #expect(h.stoppedCommands.count == 1)
                    #expect(h.stoppedCommands[0].turnID == "live-A")
                    if authorityMode { #expect(h.stoppedCommands[0].generation == 42) }
                    #expect(h.control.cancelledHeldTokens.isEmpty)
                }
            }
        }
    }

    @Test func lostReceiptQueuedAskCorrelatesTokenAndSurvivesPromotionAndHangUp() throws {
        // (a) & (b) Cancel while prompt.submit is outstanding -> receipt lost -> session.resume
        // reports another prompt running and our ask in queuedHead -> reconcileAttachedQueue adds
        // a nil-token entry, then reconcileLostReceiptRunning upgrades it in place (no duplicate),
        // preserves stop intent across promotion AND across TalkSession.end() hang-up, never
        // touches the preceding unrelated task, and immediately stops the recovered queued ask
        // when it actually promotes.
        for hangUpBeforeRecovery in [false, true] {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var promotedHeldTurns: [UUID: String] = [:]
            var withdrawnHeldTokens: Set<UUID> = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            actions.onMarkHeldTokenCancelled = { token in
                _ = control.markHeldTokenCancelled(token)
            }
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-lost-prov", requiresGatewayReceipt: true)
                return .started(turnID: "live-lost-prov")
            }

            bridge.handleToolCall(name: "ask_hermes", callID: "call-lr-ask",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-lost-prov"
            actions.snapshot.liveUserText = "Check disk"

            // User cancels while prompt.submit is still in flight.
            bridge.handleToolCall(name: "cancel_hermes", callID: "call-lr-cancel", arguments: nil, actions: actions)
            let preStop = control.requestStop(
                turnID: "live-lost-prov",
                currentLiveTurnID: "live-lost-prov",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            )
            #expect(preStop == .deferUntilConfirmed)
            var stoppedTurns: [String] = []

            if hangUpBeforeRecovery {
                // TalkSession.end() resets LiveDelegationBridge before receipt recovery or promotion.
                bridge.reset()
            }

            // Socket drops; arrival(of:) runs attachGatewayChat while live == "live-lost-prov".
            // Cover both legacy (`inflight` + `queued`) and authority (`pending` without `inflight`) shapes.
            let resumeSnapshot: JSONValue = hangUpBeforeRecovery
                ? .object([
                    "running": .bool(true),
                    "pending": .array([
                        .object(["status": .string("started"), "text": .string("Other device billing task"), "steering": .bool(false)]),
                        .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                    ]),
                ])
                : .object([
                    "running": .bool(true),
                    "inflight": .object(["user": .string("Other device billing task"), "assistant": .string("")]),
                    "queued": .object(["user": .string("Check disk")]),
                ])
            let runningPrompt = GatewayQueue.runningPrompt(in: resumeSnapshot)
            #expect(runningPrompt == "Other device billing task")
            let rawQueuedHead = GatewayQueue.queuedPrompt(in: resumeSnapshot)
            let attachPlan = VoiceHeldTurnCoordinator.planAttach(
                running: true,
                hasLive: true,
                inflightUser: runningPrompt,
                rawQueuedHead: rawQueuedHead,
                gatewayHeld: gatewayHeld
            )
            #expect(attachPlan == .reconcileOnly)
            // attachGatewayChat appends the nil-token recovered head entry.
            let attachedQueue = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                displayHead: rawQueuedHead,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            #expect(attachedQueue.dropped == nil)
            #expect(gatewayHeld.entries.count == 1)
            #expect(gatewayHeld.entries[0].voiceRedirectToken == nil)
            #expect(expectedFromGateway.count == 1)
            #expect(expectedFromGateway[0].voiceRedirectToken == nil)

            // runGatewayTurn case .running: reconciles against attachedInflightUser + attachedQueuedHead.
            let lostAction = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-lost-prov",
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                isDelegatedVoice: true,
                inflightUser: runningPrompt,
                queuedHead: rawQueuedHead,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .repurposedQueuedBehindOther(let heldToken, let repurposed, let droppedRedirects, _, let keepQueueUncertain) = lostAction else {
                Issue.record("Expected .repurposedQueuedBehindOther, got \(lostAction)")
                return
            }
            #expect(!keepQueueUncertain)
            #expect(droppedRedirects.isEmpty)
            #expect(repurposed.heldToken == heldToken)
            #expect(repurposedProvisionalTurns["live-lost-prov"] == repurposed)
            // Upgraded in place: ZERO duplicate held entries!
            #expect(gatewayHeld.entries.count == 1)
            #expect(gatewayHeld.entries[0].voiceRedirectToken == heldToken)
            #expect(gatewayHeld.entries[0].isOwn)
            #expect(expectedFromGateway.count == 1)
            #expect(expectedFromGateway[0].voiceRedirectToken == heldToken)
            // Preceding unrelated turn is NEVER stopped and cannot be controlled by voice.
            #expect(stoppedTurns.isEmpty)
            #expect(!control.canControl(
                turnID: "live-lost-prov",
                currentLiveTurnID: "live-lost-prov",
                isRemoteTurn: true,
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
            ))
            #expect(control.cancelledHeldTokens == [heldToken])

            if !hangUpBeforeRecovery {
                actions.snapshot.repurposedProvisionalTurns = repurposedProvisionalTurns
                _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
                #expect(bridge.cancelledHeldTokens == [heldToken])
            }

            // Preceding unrelated task settles and clears live turn; cancelledHeldTokens survives!
            _ = control.clearLiveTurn()
            #expect(control.cancelledHeldTokens == [heldToken])

            // Hermes now promotes the recovered queued ask (tested via production attach + beginRemoteTurn).
            let promoteSnapshot: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
            ])
            let promoInflight = InflightTurn(snapshot: promoteSnapshot)
            let promoQueued = GatewayQueue.queuedPrompt(in: promoteSnapshot)
            let promoPlan = VoiceHeldTurnCoordinator.planAttach(
                running: true,
                hasLive: false,
                inflightUser: promoInflight?.user,
                rawQueuedHead: promoQueued,
                gatewayHeld: gatewayHeld
            )
            #expect(promoPlan == .promoteAndBeginRemoteThenReconcile)
            let promoted = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: "live-recovered-succ",
                promoteExpected: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            #expect(promoted.promotedTokens == [heldToken])
            #expect(promotedHeldTurns == [heldToken: "live-recovered-succ"])
            let remoteControl = control.beginRemoteTurn(
                liveID: "live-recovered-succ",
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                promotedTokensForLive: promoted.promotedTokens
            )
            #expect(remoteControl.shouldStopImmediately)
            if remoteControl.shouldStopImmediately {
                stoppedTurns.append("live-recovered-succ")
            }
            #expect(stoppedTurns == ["live-recovered-succ"])
            #expect(control.cancelledHeldTokens.isEmpty)

            if !hangUpBeforeRecovery {
                actions.snapshot.liveTurnID = nil
                actions.snapshot.promotedHeldTurns = promotedHeldTurns
                actions.snapshot.settledTurns = [
                    .init(id: "live-lost-prov", userText: "Other device billing task", answer: "Billing ok.", wasInterrupted: false),
                    .init(id: "live-recovered-succ", userText: "Check disk", answer: "Partial.", wasInterrupted: true),
                ]
                let swallowed = bridge.sync(snapshot: actions.snapshot, actions: actions)
                #expect(swallowed)
                #expect(actions.spoken.isEmpty)
                #expect(!bridge.isConsultActive)
            }
        }

        // (c) Pre-receipt Steer + lost receipt + resume shows ask in queuedHead -> upgrades
        // nil-token entry, carries steer onto heldToken without touching the unrelated running
        // turn, and dispatches the steer onto the promoted owned successor on promotion.
        do {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var promotedHeldTurns: [UUID: String] = [:]
            var withdrawnHeldTokens: Set<UUID> = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()

            _ = control.beginSubmit(turnID: "live-lost-steer", requiresGatewayReceipt: true)
            let steerToken = UUID()
            let decision = control.requestRedirect(
                turnID: "live-lost-steer", token: steerToken, text: "Only /var", aside: .live,
                delegationID: "del-lr-steer", currentLiveTurnID: "live-lost-steer", isRemoteTurn: false,
                promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
            )
            #expect(decision == .deferUntilConfirmed)

            _ = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                displayHead: "Check disk",
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-lost-steer",
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                isDelegatedVoice: true,
                inflightUser: "Other device task",
                queuedHead: "Check disk",
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .repurposedQueuedBehindOther(let heldToken, _, let droppedRedirects, _, let keepQueueUncertain) = action else {
                Issue.record("Expected .repurposedQueuedBehindOther, got \(action)")
                return
            }
            #expect(!keepQueueUncertain)
            #expect(droppedRedirects.isEmpty)
            #expect(gatewayHeld.entries.count == 1)
            #expect(gatewayHeld.entries[0].voiceRedirectToken == heldToken)

            _ = control.clearLiveTurn()
            let promoted = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: "live-steer-succ",
                promoteExpected: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            let remoteControl = control.beginRemoteTurn(
                liveID: "live-steer-succ",
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                promotedTokensForLive: promoted.promotedTokens
            )
            #expect(!remoteControl.shouldStopImmediately)
            #expect(remoteControl.redirectsToDispatch.map(\.token) == [steerToken])
            #expect(remoteControl.redirectsToDispatch.map(\.text) == ["Only /var"])
        }

        // (d) Lost receipt with pending Cancel when NEITHER inflightUser NOR queuedHead matches:
        // fails closed without touching the running turn AND surfaces an explicit unconfirmed-cancel
        // systemNote so voice never silently leaves a false "cancelled" claim standing.
        do {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-lost-unknown", requiresGatewayReceipt: true)
                return .started(turnID: "live-lost-unknown")
            }
            bridge.handleToolCall(name: "ask_hermes", callID: "call-unk-ask",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-lost-unknown"
            bridge.handleToolCall(name: "cancel_hermes", callID: "call-unk-cancel", arguments: nil, actions: actions)
            let unkStop = control.requestStop(
                turnID: "live-lost-unknown", currentLiveTurnID: "live-lost-unknown",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            )
            #expect(unkStop == .deferUntilConfirmed)

            let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-lost-unknown",
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                isDelegatedVoice: true,
                inflightUser: nil,
                queuedHead: nil,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .failedClosed(let hadDeferredStop, let droppedRedirects) = action else {
                Issue.record("Expected .failedClosed, got \(action)")
                return
            }
            #expect(hadDeferredStop)
            #expect(droppedRedirects.isEmpty)
            #expect(unconfirmedCancelledTurnIDs == ["live-lost-unknown"])

            actions.snapshot.unconfirmedCancelledTurnIDs = unconfirmedCancelledTurnIDs
            _ = bridge.sync(snapshot: actions.snapshot, actions: actions)
            #expect(actions.notes.contains { $0.0.contains("could not confirm whether Hermes stopped") })
            #expect(actions.consumedUnconfirmedCancels == ["live-lost-unknown"])

            // A second bridge on a later call in the same chat MUST emit ZERO stale failure notice
            // even if handed the exact same snapshot still containing the old turn ID!
            var secondCallBridge = LiveDelegationBridge()
            let secondActions = FakeActions()
            secondActions.snapshot.unconfirmedCancelledTurnIDs = unconfirmedCancelledTurnIDs
            _ = secondCallBridge.sync(snapshot: secondActions.snapshot, actions: secondActions)
            secondCallBridge.handleToolCall(
                name: "ask_hermes",
                callID: "call-second-call-ask",
                arguments: .object(["request": .string("Check weather")]),
                actions: secondActions
            )
            #expect(secondActions.notes.filter { $0.0.contains("could not confirm whether Hermes stopped") }.isEmpty)
            #expect(secondActions.consumedUnconfirmedCancels.isEmpty)
        }

        // (e) Lost receipt behind a predecessor turn OLDER than 15 seconds where Hermes already
        // persisted the `_queued_prompt` row: LostPrompt sees `.stored` while `running == true`
        // (and `wasTaken` is false past 15 s). Positive `attachedQueuedHead` evidence MUST route
        // `resolveLostReceiptArrival` to `.running` (NEVER `.unfollowed`) so Cancel survives
        // recovery, hang-up, and stops the queued ask on promotion without touching the predecessor.
        for hangUpBeforePromotion in [false, true] {
            let sentAt = Date(timeIntervalSince1970: 1_700_000_100)
            let olderTurnStartedAt = sentAt.addingTimeInterval(-60) // > 15 s before send!
            let lostPrompt = LostPrompt(knownNewestID: 20, sentAt: sentAt)
            let storedWithQueuedRow = try JSONDecoder().decode([SessionMessage].self, from: Data(#"""
            [
                {"id": 20, "role": "assistant", "content": "Earlier."},
                {"id": 21, "role": "user", "content": "Long running deploy"},
                {"id": 22, "role": "user", "content": "Check disk", "display_metadata": "{\"_queued_prompt\": true}"}
            ]
            """#.utf8))
            #expect(!lostPrompt.wasTaken(running: true, turnStartedAt: olderTurnStartedAt))
            let finding = lostPrompt.finding(running: true, turnStartedAt: olderTurnStartedAt, messages: storedWithQueuedRow)
            #expect(finding == .stored)

            let positiveMatch = VoiceHeldTurnCoordinator.hasPositiveRecoveredRunningMatch(
                running: true,
                submittedPrompt: "Check disk",
                inflightUser: "Long running deploy",
                queuedHead: "Check disk"
            )
            #expect(positiveMatch)
            let arrival = VoiceHeldTurnCoordinator.resolveLostReceiptArrival(
                finding: finding,
                running: true,
                submittedPrompt: "Check disk",
                inflightUser: "Long running deploy",
                queuedHead: "Check disk"
            )
            #expect(arrival == .running)

            // Also verify unrelated older running turn WITHOUT matching queuedHead still yields .unfollowed.
            let unrelatedArrival = VoiceHeldTurnCoordinator.resolveLostReceiptArrival(
                finding: finding,
                running: true,
                submittedPrompt: "Check disk",
                inflightUser: "Long running deploy",
                queuedHead: nil
            )
            #expect(unrelatedArrival == .unfollowed)

            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var promotedHeldTurns: [UUID: String] = [:]
            var withdrawnHeldTokens: Set<UUID> = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            var bridge = LiveDelegationBridge()
            let actions = FakeActions()
            actions.onMarkHeldTokenCancelled = { token in _ = control.markHeldTokenCancelled(token) }
            actions.onSubmit = { _, _ in
                _ = control.beginSubmit(turnID: "live-old-pred", requiresGatewayReceipt: true)
                return .started(turnID: "live-old-pred")
            }

            bridge.handleToolCall(name: "ask_hermes", callID: "call-old-ask",
                                  arguments: .object(["request": .string("Check disk")]), actions: actions)
            actions.snapshot.liveTurnID = "live-old-pred"
            bridge.handleToolCall(name: "cancel_hermes", callID: "call-old-cancel", arguments: nil, actions: actions)
            let preStop = control.requestStop(
                turnID: "live-old-pred", currentLiveTurnID: "live-old-pred",
                isRemoteTurn: false, promotedVoiceTurnIDs: []
            )
            #expect(preStop == .deferUntilConfirmed)
            if hangUpBeforePromotion { bridge.reset() }

            _ = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                rawHead: "Check disk",
                displayHead: "Check disk",
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-old-pred",
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 20,
                isDelegatedVoice: true,
                inflightUser: "Long running deploy",
                queuedHead: "Check disk",
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .repurposedQueuedBehindOther(let heldToken, _, _, _, let keepQueueUncertain) = action else {
                Issue.record("Expected .repurposedQueuedBehindOther, got \(action)")
                return
            }
            #expect(!keepQueueUncertain)
            // Predecessor (>15 s old) is NEVER controlled/stopped.
            #expect(!control.canControl(
                turnID: "live-old-pred",
                currentLiveTurnID: "live-old-pred",
                isRemoteTurn: true,
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
            ))
            #expect(control.cancelledHeldTokens == [heldToken])

            // When the older predecessor finishes and the queued ask promotes, Stop fires immediately!
            _ = control.clearLiveTurn()
            let promoted = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: "live-old-succ",
                promoteExpected: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            let remoteControl = control.beginRemoteTurn(
                liveID: "live-old-succ",
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                promotedTokensForLive: promoted.promotedTokens
            )
            #expect(remoteControl.shouldStopImmediately)
            #expect(control.cancelledHeldTokens.isEmpty)
        }
    }

    @Test func multiPendingLostReceiptCorrelatesBehindFirstQueuedAndFailsClosedOnDuplicates() throws {
        // (1) Lost receipt with `running=true`, gen 41, NO `turn_started_at`, and
        // `pending=[started "Deploy docs", queued "Review billing", queued "Check disk"]`:
        // MUST preserve separate ordered authority envelopes, send ZERO Cancel/Steer to
        // "Deploy docs" (gen 41) AND ZERO to "Review billing" (gen 42), and execute Cancel
        // (including across hang-up) or carried Steer ONLY when "Check disk" promotes at gen 43.
        for isSteer in [false, true] {
            for hangUpBeforeRecovery in [false, true] {
                if isSteer && hangUpBeforeRecovery { continue }
                var gatewayHeld = GatewayHeldQueue<String>()
                var expectedFromGateway: [ExpectedGatewayTurn] = []
                var promotedHeldTurns: [UUID: String] = [:]
                var withdrawnHeldTokens: Set<UUID> = []
                var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
                var unconfirmedCancelledTurnIDs: Set<String> = []
                var control = VoiceTurnControl()
                var executionFence = ExecutionFence()
                var bridge = LiveDelegationBridge()
                let actions = FakeActions()
                actions.onMarkHeldTokenCancelled = { token in
                    _ = control.markHeldTokenCancelled(token)
                }
                actions.onSubmit = { _, _ in
                    _ = control.beginSubmit(turnID: "live-multi-prov", requiresGatewayReceipt: true)
                    return .started(turnID: "live-multi-prov")
                }

                bridge.handleToolCall(name: "ask_hermes", callID: "call-mp-ask",
                                      arguments: .object(["request": .string("Check disk")]), actions: actions)
                actions.snapshot.liveTurnID = "live-multi-prov"
                actions.snapshot.liveUserText = "Check disk"
                executionFence.event(41, turn: "live-multi-prov")

                var steerToken: UUID?
                if isSteer {
                    let tok = UUID()
                    steerToken = tok
                    let decision = control.requestRedirect(
                        turnID: "live-multi-prov", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-mp", currentLiveTurnID: "live-multi-prov", isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    #expect(decision == .deferUntilConfirmed)
                } else {
                    bridge.handleToolCall(name: "cancel_hermes", callID: "call-mp-cancel", arguments: nil, actions: actions)
                    #expect(control.requestStop(
                        turnID: "live-multi-prov",
                        currentLiveTurnID: "live-multi-prov",
                        isRemoteTurn: false,
                        promotedVoiceTurnIDs: []
                    ) == .deferUntilConfirmed)
                }

                if hangUpBeforeRecovery {
                    // Simulate TalkSession.end() before lost-receipt recovery or promotion.
                    bridge.reset()
                }

                // Authority resume with 3 ordered entries and NO `turn_started_at` / NO `inflight`.
                let resumeSnapshot: JSONValue = .object([
                    "running": .bool(true),
                    "execution_generation": .number(41),
                    "pending": .array([
                        .object(["status": .string("started"), "text": .string("Deploy docs"), "steering": .bool(false)]),
                        .object(["status": .string("queued"), "text": .string("Review billing"), "steering": .bool(false)]),
                        .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                    ]),
                ])
                let runningPrompt = GatewayQueue.runningPrompt(in: resumeSnapshot)
                let queuedPrompts = GatewayQueue.queuedPrompts(in: resumeSnapshot)
                let usesAuthorityPending = GatewayQueue.usesAuthorityPending(in: resumeSnapshot)
                #expect(runningPrompt == "Deploy docs")
                #expect(queuedPrompts == ["Review billing", "Check disk"])
                #expect(usesAuthorityPending)

                let lostPrompt = LostPrompt(knownNewestID: 10, sentAt: Date.now)
                let finding = lostPrompt.finding(running: true, turnStartedAt: nil, messages: nil)
                #expect(finding == .taken)
                let arrival = VoiceHeldTurnCoordinator.resolveLostReceiptArrival(
                    finding: finding,
                    running: true,
                    submittedPrompt: "Check disk",
                    inflightUser: runningPrompt,
                    queuedPrompts: queuedPrompts
                )
                #expect(arrival == .running)

                // attachGatewayChat reconciles full ordered authority pending list.
                let attachResult = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                    rawHead: queuedPrompts.first,
                    displayHead: queuedPrompts.first,
                    rawQueuedPrompts: queuedPrompts,
                    displayPrompts: queuedPrompts,
                    usesAuthorityPending: usesAuthorityPending,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway
                )
                #expect(attachResult.dropped == nil)
                #expect(gatewayHeld.envelopes.count == 2)

                let lostAction = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                    liveID: "live-multi-prov",
                    submittedPrompt: "Check disk",
                    itemLine: "Check disk",
                    itemText: "Check disk",
                    item: "Check disk",
                    isTextOnly: true,
                    after: 10,
                    isDelegatedVoice: true,
                    inflightUser: runningPrompt,
                    queuedHead: queuedPrompts.first,
                    queuedPrompts: queuedPrompts,
                    displayPrompts: queuedPrompts,
                    usesAuthorityPending: usesAuthorityPending,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    repurposedProvisionalTurns: &repurposedProvisionalTurns,
                    unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                    voiceTurnControl: &control
                )
                guard case .repurposedQueuedBehindOther(let heldToken, _, let droppedRedirects, _, let keepQueueUncertain) = lostAction else {
                    Issue.record("Expected .repurposedQueuedBehindOther, got \(lostAction)")
                    return
                }
                #expect(!keepQueueUncertain)
                #expect(droppedRedirects.isEmpty)
                // Separate envelopes preserved: index 0 is "Review billing" (nil token), index 1 is "Check disk" (heldToken).
                #expect(gatewayHeld.envelopes.count == 2)
                #expect(gatewayHeld.envelopes[0].map(\.line) == ["Review billing"])
                #expect(gatewayHeld.envelopes[0][0].voiceRedirectToken == nil)
                #expect(gatewayHeld.envelopes[1].map(\.line) == ["Check disk"])
                #expect(gatewayHeld.envelopes[1][0].voiceRedirectToken == heldToken)
                #expect(expectedFromGateway.map(\.voiceRedirectToken) == [nil, heldToken])
                // ZERO control allowed on gen 41 ("Deploy docs").
                #expect(!control.canControl(
                    turnID: "live-multi-prov",
                    currentLiveTurnID: "live-multi-prov",
                    isRemoteTurn: true,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
                ))

                // Gen 41 ("Deploy docs") ends; gen 42 ("Review billing") starts.
                _ = control.clearLiveTurn()
                let promoBilling = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                    liveTurnID: "live-billing-42",
                    promoteExpected: true,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                )
                executionFence.event(42, turn: "live-billing-42")
                let controlBilling = control.beginRemoteTurn(
                    liveID: "live-billing-42",
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: promoBilling.promotedTokens
                )
                // ZERO Cancel or Steer on gen 42 ("Review billing")!
                #expect(promoBilling.promotedTokens.isEmpty)
                #expect(!controlBilling.shouldStopImmediately)
                #expect(controlBilling.redirectsToDispatch.isEmpty)
                #expect(!control.canControl(
                    turnID: "live-billing-42",
                    currentLiveTurnID: "live-billing-42",
                    isRemoteTurn: true,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
                ))
                // "Check disk" remains intact at index 0.
                #expect(gatewayHeld.envelopes.count == 1)
                #expect(gatewayHeld.envelopes[0][0].voiceRedirectToken == heldToken)

                // Gen 42 ("Review billing") ends; gen 43 ("Check disk") promotes!
                _ = control.clearLiveTurn()
                let promoCheck = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                    liveTurnID: "live-check-43",
                    promoteExpected: true,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                )
                executionFence.event(43, turn: "live-check-43")
                let controlCheck = control.beginRemoteTurn(
                    liveID: "live-check-43",
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: promoCheck.promotedTokens
                )
                #expect(promoCheck.promotedTokens == [heldToken])
                #expect(promotedHeldTurns == [heldToken: "live-check-43"])
                #expect(executionFence.generation(for: "live-check-43") == 43)
                if let steerToken {
                    #expect(!controlCheck.shouldStopImmediately)
                    #expect(controlCheck.redirectsToDispatch.map(\.token) == [steerToken])
                    #expect(controlCheck.redirectsToDispatch.map(\.text) == ["Only /var"])
                } else {
                    #expect(controlCheck.shouldStopImmediately)
                    let wireParams = try GatewaySocket.interruptParams(
                        sessionID: "rt-1", profile: nil, generation: executionFence.generation(for: "live-check-43"), authority: true
                    )
                    #expect(wireParams["execution_generation"] == .number(43))
                    #expect(control.cancelledHeldTokens.isEmpty)
                }
                #expect(gatewayHeld.isEmpty)
                #expect(expectedFromGateway.isEmpty)
            }
        }

        // (2) Ambiguous duplicate `pending` payloads MUST fail closed safely with ZERO controls:
        // (a) running + queued both match ("Check disk" started AND queued behind "Review billing")
        // (b) two queued entries both match ("Deploy docs" started, two "Check disk" queued)
        let ambiguousPayloads: [JSONValue] = [
            .object([
                "running": .bool(true),
                "execution_generation": .number(41),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                    .object(["status": .string("queued"), "text": .string("Review billing"), "steering": .bool(false)]),
                    .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                ]),
            ]),
            .object([
                "running": .bool(true),
                "execution_generation": .number(41),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Deploy docs"), "steering": .bool(false)]),
                    .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                    .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                ]),
            ]),
        ]
        for snapshot in ambiguousPayloads {
            let runningPrompt = GatewayQueue.runningPrompt(in: snapshot)
            let queuedPrompts = GatewayQueue.queuedPrompts(in: snapshot)
            #expect(VoiceTurnControl.classifyRecoveredRunning(
                submittedPrompt: "Check disk",
                inflightUser: runningPrompt,
                queuedPrompts: queuedPrompts
            ) == .ambiguousOrUnowned)

            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            _ = control.beginSubmit(turnID: "live-ambig", requiresGatewayReceipt: true)
            let ambigStop = control.requestStop(
                turnID: "live-ambig",
                currentLiveTurnID: "live-ambig",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            )
            #expect(ambigStop == .deferUntilConfirmed)

            let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-ambig",
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                isDelegatedVoice: true,
                inflightUser: runningPrompt,
                queuedHead: queuedPrompts.first,
                queuedPrompts: queuedPrompts,
                displayPrompts: queuedPrompts,
                usesAuthorityPending: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .failedClosed(let hadDeferredStop, let droppedRedirects) = action else {
                Issue.record("Expected .failedClosed, got \(action)")
                return
            }
            #expect(hadDeferredStop)
            #expect(droppedRedirects.isEmpty)
            #expect(unconfirmedCancelledTurnIDs == ["live-ambig"])
            #expect(repurposedProvisionalTurns.isEmpty)
            #expect(control.cancelledHeldTokens.isEmpty)
            #expect(!control.canControl(
                turnID: "live-ambig",
                currentLiveTurnID: "live-ambig",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            ))
        }
    }

    @Test func authorityAdmittedReceiptCorrelatesBeforeAuthorizingVoiceControls() throws {
        // (1) Exact busy authority race: local voice ask A ("Check disk") starts (`live-prov-A`),
        // intervening device B ("Deploy docs") sends `message.start` stamping gen 41 onto `live-prov-A`,
        // user issues Cancel (with optional hang-up) or Steer ("Only /var"), then authority
        // `prompt.submit` returns `.admitted` (`status: "queued"`, `admission_id`, `ref`,
        // `execution_generation: null`). `session.resume` reports `running=true`, gen 41,
        // `pending=[started B, queued A]` (and also `[started B, queued C, queued A]`).
        // Assert ZERO Cancel/Steer sent on gen 41 (and zero on C at 42), and EXACTLY ONE
        // Cancel or Steer sent when A promotes at gen 42 (or 43).
        let admittedWire: JSONValue = .object([
            "admission_id": .string("adm-busy-1"),
            "ref": .object(["profile_id": .string("default"), "session_id": .string("stored-1")]),
            "sequence": .number(2),
            "status": .string("queued"),
            "outcome": .null,
            "authority_epoch": .number(1),
            "execution_generation": .null,
        ])
        let submitOutcome = SubmitAnswer(result: admittedWire)
        #expect(submitOutcome == .admitted(admissionID: "adm-busy-1"))
        #expect(submitOutcome.ownsTheNextTurn)
        #expect(!submitOutcome.startedItsTurn)

        for withIntermediateC in [false, true] {
            for isSteer in [false, true] {
                var gatewayHeld = GatewayHeldQueue<String>()
                var expectedFromGateway: [ExpectedGatewayTurn] = []
                var promotedHeldTurns: [UUID: String] = [:]
                var withdrawnHeldTokens: Set<UUID> = []
                var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
                var unconfirmedCancelledTurnIDs: Set<String> = []
                var control = VoiceTurnControl()
                var executionFence = ExecutionFence()
                var nextTurn = NextTurnHold<GatewayEvent>()
                var stoppedCommands: [(turnID: String, generation: Int?)] = []
                var dispatchedRedirects: [(turnID: String, generation: Int?, token: UUID, text: String)] = []

                // Local provisional voice ask A begins unconfirmed.
                var liveID: String? = "live-prov-A"
                var liveIsFinished = false
                var isFinishing = false
                _ = control.beginSubmit(turnID: "live-prov-A", requiresGatewayReceipt: true)

                // Intervening device B's `message.start` arrives before `prompt.submit` returns,
                // stamping generation 41 onto A's provisional `live-prov-A`!
                executionFence.event(41, turn: liveID)
                #expect(executionFence.generation(for: "live-prov-A") == 41)

                // User cancels or steers before `.admitted` receipt arrives -> deferred!
                var steerToken: UUID?
                if isSteer {
                    let tok = UUID()
                    steerToken = tok
                    let redirectRes = control.requestRedirect(
                        turnID: "live-prov-A", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-adm", currentLiveTurnID: liveID, isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    #expect(redirectRes == .deferUntilConfirmed)
                } else {
                    let stopRes = control.requestStop(
                        turnID: "live-prov-A",
                        currentLiveTurnID: liveID,
                        isRemoteTurn: false,
                        promotedVoiceTurnIDs: []
                    )
                    #expect(stopRes == .deferUntilConfirmed)
                }

                // Authority `prompt.submit` returns `.admitted` -> correlate via `session.resume`.
                var pendingEntries: [JSONValue] = [
                    .object(["status": .string("started"), "text": .string("Deploy docs"), "steering": .bool(false)]),
                ]
                if withIntermediateC {
                    pendingEntries.append(.object(["status": .string("queued"), "text": .string("Review billing"), "steering": .bool(false)]))
                }
                pendingEntries.append(.object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]))
                let resumeSnapshot: JSONValue = .object([
                    "running": .bool(true),
                    "execution_generation": .number(41),
                    "pending": .array(pendingEntries),
                ])

                let admissionAction = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                    liveID: "live-prov-A",
                    liveIsFinished: liveIsFinished,
                    turnGeneration: executionFence.generation(for: "live-prov-A"),
                    submittedPrompt: "Check disk",
                    itemLine: "Check disk",
                    itemText: "Check disk",
                    item: "Check disk",
                    isTextOnly: true,
                    after: 10,
                    snapshot: resumeSnapshot,
                    displayPrompts: GatewayQueue.queuedPrompts(in: resumeSnapshot),
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    repurposedProvisionalTurns: &repurposedProvisionalTurns,
                    unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                    voiceTurnControl: &control
                )
                guard case .repurposedQueuedBehindOther(let running, let heldToken, _, let droppedRedirects, _, _, let keepQueueUncertain) = admissionAction else {
                    Issue.record("Expected .repurposedQueuedBehindOther, got \(admissionAction)")
                    return
                }
                #expect(!keepQueueUncertain)
                #expect(running)
                #expect(droppedRedirects.isEmpty)
                // ZERO Cancel or Steer released onto gen 41 (B)!
                #expect(stoppedCommands.isEmpty)
                #expect(dispatchedRedirects.isEmpty)
                #expect(!control.canControl(
                    turnID: "live-prov-A",
                    currentLiveTurnID: liveID,
                    isRemoteTurn: true,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
                ))
                #expect(gatewayHeld.envelopes.count == (withIntermediateC ? 2 : 1))

                // B finishes at gen 41, next turn starts via NextTurnHold -> releaseNextTurn.
                liveIsFinished = true
                isFinishing = true
                let nextGenAfterB = 42
                let nextStart = GatewayEvent(type: "message.start", sessionID: "rt-1", seq: 20, payload: .object([:]), replayEpoch: "ep-1", executionGeneration: nextGenAfterB)
                let heldNext = nextTurn.holds(nextStart, startsTurn: true, turnEnded: liveIsFinished || isFinishing)
                #expect(heldNext)
                liveID = nil
                liveIsFinished = false
                isFinishing = false
                _ = control.clearLiveTurn()
                let released1 = nextTurn.release()
                #expect(released1.count == 1)

                if withIntermediateC {
                    // C ("Review billing") starts at gen 42: ZERO control hits C!
                    liveID = "live-C-42"
                    let promoC = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                        liveTurnID: "live-C-42",
                        promoteExpected: true,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    )
                    executionFence.event(released1[0].executionGeneration, turn: "live-C-42")
                    let ctrlC = control.beginRemoteTurn(
                        liveID: "live-C-42",
                        promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                        promotedTokensForLive: promoC.promotedTokens
                    )
                    #expect(promoC.promotedTokens.isEmpty)
                    #expect(!ctrlC.shouldStopImmediately)
                    #expect(ctrlC.redirectsToDispatch.isEmpty)

                    // C finishes at gen 42 -> A starts at gen 43.
                    liveID = nil
                    _ = control.clearLiveTurn()
                }

                let targetGen = withIntermediateC ? 43 : 42
                let targetLiveID = "live-A-\(targetGen)"
                liveID = targetLiveID
                let promoA = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                    liveTurnID: targetLiveID,
                    promoteExpected: true,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                )
                executionFence.event(targetGen, turn: targetLiveID)
                let ctrlA = control.beginRemoteTurn(
                    liveID: targetLiveID,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: promoA.promotedTokens
                )
                if ctrlA.shouldStopImmediately {
                    stoppedCommands.append((targetLiveID, executionFence.generation(for: targetLiveID)))
                }
                for deferred in ctrlA.redirectsToDispatch {
                    dispatchedRedirects.append((targetLiveID, executionFence.generation(for: targetLiveID), deferred.token, deferred.text))
                }

                #expect(promoA.promotedTokens == [heldToken])
                #expect(promotedHeldTurns == [heldToken: targetLiveID])
                if let steerToken {
                    #expect(stoppedCommands.isEmpty)
                    #expect(dispatchedRedirects.count == 1)
                    #expect(dispatchedRedirects[0].turnID == targetLiveID)
                    #expect(dispatchedRedirects[0].generation == targetGen)
                    #expect(dispatchedRedirects[0].token == steerToken)
                } else {
                    #expect(dispatchedRedirects.isEmpty)
                    #expect(stoppedCommands.count == 1)
                    #expect(stoppedCommands[0].turnID == targetLiveID)
                    #expect(stoppedCommands[0].generation == targetGen)
                    let wireParams = try GatewaySocket.interruptParams(
                        sessionID: "rt-1", profile: nil, generation: stoppedCommands[0].generation, authority: true
                    )
                    #expect(wireParams["execution_generation"] == .number(Double(targetGen)))
                    #expect(control.cancelledHeldTokens.isEmpty)
                }
            }
        }

        // (2) Idle authority chat (`running == false`, `pending=[queued A]`): stays unconfirmed
        // via `.awaitStartVerification` until `message.start` triggers verification, then confirms
        // on owned start (`gen 42`) OR repurposes if B raced in ahead.
        do {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            var executionFence = ExecutionFence()
            _ = control.beginSubmit(turnID: "live-idle-A", requiresGatewayReceipt: true)
            let idleStop = control.requestStop(
                turnID: "live-idle-A",
                currentLiveTurnID: "live-idle-A",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            )
            #expect(idleStop == .deferUntilConfirmed)

            let idleSnapshot: JSONValue = .object([
                "running": .bool(false),
                "pending": .array([
                    .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                ]),
            ])
            let step1 = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                liveID: "live-idle-A",
                liveIsFinished: false,
                turnGeneration: nil,
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                snapshot: idleSnapshot,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .awaitStartVerification = step1 else {
                Issue.record("Expected .awaitStartVerification, got \(step1)")
                return
            }
            #expect(!control.canControl(
                turnID: "live-idle-A",
                currentLiveTurnID: "live-idle-A",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            ))

            // `message.start` (gen 42) arrives -> verify sees owned running -> confirms at gen 42.
            executionFence.event(42, turn: "live-idle-A")
            let startedSnapshot: JSONValue = .object([
                "running": .bool(true),
                "execution_generation": .number(42),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                ]),
            ])
            let step2 = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                liveID: "live-idle-A",
                liveIsFinished: false,
                turnGeneration: executionFence.generation(for: "live-idle-A"),
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                snapshot: startedSnapshot,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .confirmOwnedRunning(let actions, let snapGen) = step2 else {
                Issue.record("Expected .confirmOwnedRunning, got \(step2)")
                return
            }
            #expect(actions.shouldStop)
            #expect(snapGen == 42)
            #expect(executionFence.generation(for: "live-idle-A") == 42)
        }

        // (3) Generation-mismatch race: B stamped gen 41 on `live-prov-A`, then B finished on server
        // and A started at gen 42 before `session.resume` returned `[started A, gen 42]`.
        // MUST NOT confirm with stale gen 41; returns `.repurposedPendingPromotion` for gen 42!
        do {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            var control = VoiceTurnControl()
            var executionFence = ExecutionFence()
            _ = control.beginSubmit(turnID: "live-prov-genrace", requiresGatewayReceipt: true)
            executionFence.event(41, turn: "live-prov-genrace")
            let genRaceStop = control.requestStop(
                turnID: "live-prov-genrace",
                currentLiveTurnID: "live-prov-genrace",
                isRemoteTurn: false,
                promotedVoiceTurnIDs: []
            )
            #expect(genRaceStop == .deferUntilConfirmed)

            let snapGen42: JSONValue = .object([
                "running": .bool(true),
                "execution_generation": .number(42),
                "pending": .array([
                    .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                ]),
            ])
            let action = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                liveID: "live-prov-genrace",
                liveIsFinished: false,
                turnGeneration: executionFence.generation(for: "live-prov-genrace"),
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                snapshot: snapGen42,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .repurposedPendingPromotion(let heldToken, _, let pending, _, _, _) = action else {
                Issue.record("Expected .repurposedPendingPromotion, got \(action)")
                return
            }
            #expect(pending.executionGeneration == 42)
            #expect(pending.promotedTokens == [heldToken])
            #expect(control.cancelledHeldTokens == [heldToken])
            #expect(!control.canControl(
                turnID: "live-prov-genrace",
                currentLiveTurnID: "live-prov-genrace",
                isRemoteTurn: true,
                promotedVoiceTurnIDs: []
            ))
        }
    }

    @Test func successorRunningAtResumeDoesNotReceiveQueuedVoiceControls() throws {
        // Successor already running at resume: provisional A ("Check disk") is stamped with
        // predecessor B's generation 41, user defers Cancel (with optional hang-up) or Steer
        // ("Only /var"), then BEFORE `session.resume` returns, B finishes (`liveIsFinished = true`)
        // and successor C ("Review billing") sends `message.start(42)` into `NextTurnHold`.
        // `session.resume` reports `running = true`, gen 42, `pending = [started C, queued A]`.
        // Cover BOTH `.admitted` correlation and lost-receipt recovery, BOTH Cancel and Steer,
        // and BOTH C's `readRemoteTurn()` completing before C ends AND C finishing before its read
        // returns. Assert ZERO commands on 41 and 42, and EXACTLY ONE command on 43!
        enum ReceiptPath { case admitted, lostReceipt }
        for path in [ReceiptPath.admitted, .lostReceipt] {
            for isSteer in [false, true] {
                for cReadCompletesBeforeCEnds in [true, false] {
                    var gatewayHeld = GatewayHeldQueue<String>()
                    var expectedFromGateway: [ExpectedGatewayTurn] = []
                    var promotedHeldTurns: [UUID: String] = [:]
                    var withdrawnHeldTokens: Set<UUID> = []
                    var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
                    var unconfirmedCancelledTurnIDs: Set<String> = []
                    var control = VoiceTurnControl()
                    var executionFence = ExecutionFence()
                    var nextTurn = NextTurnHold<GatewayEvent>()
                    var gatewayQueueUncertain = false
                    var stoppedCommands: [(turnID: String, generation: Int?)] = []
                    var dispatchedRedirects: [(turnID: String, generation: Int?, token: UUID, text: String)] = []

                    // 1. Provisional A starts unconfirmed; B stamps gen 41 on `live-prov-A`.
                    var liveID: String? = "live-prov-A"
                    var liveIsFinished = false
                    var isFinishing = false
                    _ = control.beginSubmit(turnID: "live-prov-A", requiresGatewayReceipt: true)
                    executionFence.event(41, turn: liveID)

                    // 2. Defer Cancel or Steer before `session.resume` returns.
                    var steerToken: UUID?
                    if isSteer {
                        let tok = UUID()
                        steerToken = tok
                        let res = control.requestRedirect(
                            turnID: "live-prov-A", token: tok, text: "Only /var", aside: .live,
                            delegationID: "del-r17-1", currentLiveTurnID: liveID, isRemoteTurn: false,
                            promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                        )
                        #expect(res == .deferUntilConfirmed)
                    } else {
                        let res = control.requestStop(
                            turnID: "live-prov-A",
                            currentLiveTurnID: liveID,
                            isRemoteTurn: false,
                            promotedVoiceTurnIDs: []
                        )
                        #expect(res == .deferUntilConfirmed)
                    }

                    // 3. Before `session.resume` returns: B (41) completes and C's `message.start(42)`
                    // enters `NextTurnHold`.
                    liveIsFinished = true
                    let cStartEvent = GatewayEvent(
                        type: "message.start", sessionID: "rt-1", seq: 20, payload: .object([:]),
                        replayEpoch: "ep-1", executionGeneration: 42
                    )
                    let heldC = nextTurn.holds(cStartEvent, startsTurn: true, turnEnded: liveIsFinished || isFinishing)
                    #expect(heldC)

                    // 4. `session.resume` returns running C@42 + queued A.
                    let resumeCAndA: JSONValue = .object([
                        "running": .bool(true),
                        "execution_generation": .number(42),
                        "pending": .array([
                            .object(["status": .string("started"), "text": .string("Review billing"), "steering": .bool(false)]),
                            .object(["status": .string("queued"), "text": .string("Check disk"), "steering": .bool(false)]),
                        ]),
                    ])
                    let heldToken: UUID
                    switch path {
                    case .admitted:
                        let action = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                            liveID: "live-prov-A",
                            liveIsFinished: liveIsFinished,
                            turnGeneration: executionFence.generation(for: "live-prov-A"),
                            submittedPrompt: "Check disk",
                            itemLine: "Check disk",
                            itemText: "Check disk",
                            item: "Check disk",
                            isTextOnly: true,
                            after: 10,
                            snapshot: resumeCAndA,
                            displayPrompts: GatewayQueue.queuedPrompts(in: resumeCAndA),
                            gatewayHeld: &gatewayHeld,
                            expectedFromGateway: &expectedFromGateway,
                            repurposedProvisionalTurns: &repurposedProvisionalTurns,
                            unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                            voiceTurnControl: &control
                        )
                        guard case .repurposedQueuedBehindOther(let running, let tok, _, let droppedRedirects, _, _, let keepUncertain) = action else {
                            Issue.record("Expected .repurposedQueuedBehindOther, got \(action)")
                            return
                        }
                        #expect(running)
                        #expect(droppedRedirects.isEmpty)
                        #expect(keepUncertain)
                        gatewayQueueUncertain = keepUncertain
                        heldToken = tok
                    case .lostReceipt:
                        let runningPrompt = GatewayQueue.runningPrompt(in: resumeCAndA)
                        let queuedPrompts = GatewayQueue.queuedPrompts(in: resumeCAndA)
                        _ = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                            rawHead: queuedPrompts.first,
                            displayHead: queuedPrompts.first,
                            rawQueuedPrompts: queuedPrompts,
                            displayPrompts: queuedPrompts,
                            usesAuthorityPending: true,
                            gatewayHeld: &gatewayHeld,
                            expectedFromGateway: &expectedFromGateway
                        )
                        let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                            liveID: "live-prov-A",
                            liveIsFinished: liveIsFinished,
                            turnGeneration: executionFence.generation(for: "live-prov-A"),
                            snapshotGeneration: resumeCAndA["execution_generation"]?.truncatedIntValue,
                            submittedPrompt: "Check disk",
                            itemLine: "Check disk",
                            itemText: "Check disk",
                            item: "Check disk",
                            isTextOnly: true,
                            after: 10,
                            isDelegatedVoice: true,
                            inflightUser: runningPrompt,
                            queuedHead: queuedPrompts.first,
                            queuedPrompts: queuedPrompts,
                            displayPrompts: queuedPrompts,
                            usesAuthorityPending: true,
                            gatewayHeld: &gatewayHeld,
                            expectedFromGateway: &expectedFromGateway,
                            repurposedProvisionalTurns: &repurposedProvisionalTurns,
                            unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                            voiceTurnControl: &control
                        )
                        guard case .repurposedQueuedBehindOther(let tok, _, let droppedRedirects, _, let keepUncertain) = action else {
                            Issue.record("Expected .repurposedQueuedBehindOther, got \(action)")
                            return
                        }
                        #expect(droppedRedirects.isEmpty)
                        #expect(keepUncertain)
                        gatewayQueueUncertain = keepUncertain
                        heldToken = tok
                    }
                    #expect(gatewayQueueUncertain)
                    #expect(gatewayHeld.envelopes.count == 1)
                    #expect(gatewayHeld.envelopes[0][0].voiceRedirectToken == heldToken)
                    // ZERO commands on 41!
                    #expect(stoppedCommands.isEmpty)
                    #expect(dispatchedRedirects.isEmpty)

                    // 5. B finishes -> `releaseNextTurn()` releases C's buffered `message.start(42)` ->
                    // `beginRemoteTurn(promoteExpected: !gatewayQueueUncertain, executionGeneration: 42)`
                    // runs with `promoteExpected == false` -> ZERO commands on 42!
                    liveID = nil
                    liveIsFinished = false
                    isFinishing = false
                    _ = control.clearLiveTurn()
                    let released = nextTurn.release()
                    #expect(released.count == 1)
                    let cLiveID = "live-C-42"
                    liveID = cLiveID
                    let promoC = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                        liveTurnID: cLiveID,
                        promoteExpected: !gatewayQueueUncertain,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    )
                    executionFence.resumed(released[0].executionGeneration, turn: cLiveID)
                    executionFence.event(released[0].executionGeneration, turn: cLiveID)
                    let ctrlC = control.beginRemoteTurn(
                        liveID: cLiveID,
                        promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                        promotedTokensForLive: promoC.promotedTokens
                    )
                    #expect(promoC.promotedTokens.isEmpty)
                    #expect(!ctrlC.shouldStopImmediately)
                    #expect(ctrlC.redirectsToDispatch.isEmpty)
                    #expect(gatewayHeld.envelopes.count == 1)
                    #expect(gatewayHeld.envelopes[0][0].voiceRedirectToken == heldToken)

                    // 6. `readRemoteTurn()` for C (42):
                    if cReadCompletesBeforeCEnds {
                        #expect(VoiceHeldTurnCoordinator.shouldApplyRemoteTurnRead(
                            requestedTurnID: cLiveID,
                            currentLiveTurnID: liveID,
                            liveIsFinished: liveIsFinished,
                            isFinishing: isFinishing,
                            turnHasEnded: liveIsFinished || isFinishing,
                            snapshotRunning: true,
                            snapshotGeneration: 42,
                            turnGeneration: executionFence.generation(for: cLiveID)
                        ))
                        let readC = VoiceHeldTurnCoordinator.reconcileRemoteTurnRead(
                            liveTurnID: cLiveID,
                            inflightUser: GatewayQueue.runningPrompt(in: resumeCAndA),
                            rawQueuedHead: GatewayQueue.queuedPrompt(in: resumeCAndA),
                            displayHead: GatewayQueue.queuedPrompt(in: resumeCAndA),
                            rawQueuedPrompts: GatewayQueue.queuedPrompts(in: resumeCAndA),
                            displayPrompts: GatewayQueue.queuedPrompts(in: resumeCAndA),
                            usesAuthorityPending: true,
                            hasQueueInfo: true,
                            gatewayHeld: &gatewayHeld,
                            expectedFromGateway: &expectedFromGateway,
                            promotedHeldTurns: &promotedHeldTurns,
                            withdrawnHeldTokens: &withdrawnHeldTokens
                        )
                        guard case .reconciled(let attachedC) = readC else {
                            Issue.record("Expected .reconciled on C(42), got \(readC)")
                            return
                        }
                        #expect(attachedC.dropped == nil)
                        gatewayQueueUncertain = false
                        // Still ZERO commands on 42 and A remains held!
                        #expect(gatewayHeld.envelopes.count == 1)
                        #expect(gatewayHeld.envelopes[0][0].voiceRedirectToken == heldToken)
                        #expect(stoppedCommands.isEmpty)
                        #expect(dispatchedRedirects.isEmpty)
                    }

                    // 7. C (42) finishes -> A (43) starts!
                    liveID = nil
                    _ = control.clearLiveTurn()
                    let aLiveID = "live-A-43"
                    liveID = aLiveID
                    let promoAStart = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                        liveTurnID: aLiveID,
                        promoteExpected: !gatewayQueueUncertain,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        promotedHeldTurns: &promotedHeldTurns,
                        withdrawnHeldTokens: &withdrawnHeldTokens
                    )
                    executionFence.resumed(43, turn: aLiveID)
                    executionFence.event(43, turn: aLiveID)
                    if !promoAStart.promotedTokens.isEmpty {
                        let ctrlA = control.beginRemoteTurn(
                            liveID: aLiveID,
                            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                            promotedTokensForLive: promoAStart.promotedTokens
                        )
                        if ctrlA.shouldStopImmediately {
                            stoppedCommands.append((aLiveID, executionFence.generation(for: aLiveID)))
                        }
                        for deferred in ctrlA.redirectsToDispatch {
                            dispatchedRedirects.append((aLiveID, executionFence.generation(for: aLiveID), deferred.token, deferred.text))
                        }
                    } else {
                        // C finished before its read returned -> A promotes via A's `readRemoteTurn()` at gen 43!
                        let resumeA43: JSONValue = .object([
                            "running": .bool(true),
                            "execution_generation": .number(43),
                            "pending": .array([
                                .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                            ]),
                        ])
                        let readA = VoiceHeldTurnCoordinator.reconcileRemoteTurnRead(
                            liveTurnID: aLiveID,
                            inflightUser: GatewayQueue.runningPrompt(in: resumeA43),
                            rawQueuedHead: nil,
                            displayHead: nil,
                            rawQueuedPrompts: [],
                            displayPrompts: [],
                            usesAuthorityPending: true,
                            hasQueueInfo: true,
                            gatewayHeld: &gatewayHeld,
                            expectedFromGateway: &expectedFromGateway,
                            promotedHeldTurns: &promotedHeldTurns,
                            withdrawnHeldTokens: &withdrawnHeldTokens
                        )
                        guard case .promoted(let promoA, let keepUncertain, _) = readA else {
                            Issue.record("Expected .promoted on A(43), got \(readA)")
                            return
                        }
                        gatewayQueueUncertain = keepUncertain
                        let ctrlA = control.beginRemoteTurn(
                            liveID: aLiveID,
                            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                            promotedTokensForLive: promoA.promotedTokens
                        )
                        if ctrlA.shouldStopImmediately {
                            stoppedCommands.append((aLiveID, executionFence.generation(for: aLiveID)))
                        }
                        for deferred in ctrlA.redirectsToDispatch {
                            dispatchedRedirects.append((aLiveID, executionFence.generation(for: aLiveID), deferred.token, deferred.text))
                        }
                    }

                    // EXACTLY ONE command on gen 43, ZERO on 41 and 42!
                    #expect(promotedHeldTurns == [heldToken: aLiveID])
                    if let steerToken {
                        #expect(stoppedCommands.isEmpty)
                        #expect(dispatchedRedirects.count == 1)
                        #expect(dispatchedRedirects[0].turnID == aLiveID)
                        #expect(dispatchedRedirects[0].generation == 43)
                        #expect(dispatchedRedirects[0].token == steerToken)
                        #expect(dispatchedRedirects[0].text == "Only /var")
                    } else {
                        #expect(dispatchedRedirects.isEmpty)
                        #expect(stoppedCommands.count == 1)
                        #expect(stoppedCommands[0].turnID == aLiveID)
                        #expect(stoppedCommands[0].generation == 43)
                        let wireParams = try GatewaySocket.interruptParams(
                            sessionID: "rt-1", profile: nil, generation: stoppedCommands[0].generation, authority: true
                        )
                        #expect(wireParams["execution_generation"] == .number(43))
                        #expect(control.cancelledHeldTokens.isEmpty)
                    }
                    #expect(gatewayHeld.isEmpty)
                    #expect(expectedFromGateway.isEmpty)
                }
            }
        }
    }

    @Test func lostReceiptRecoveryOfflineSuccessorPromotionFullAndTruncatedReplay() throws {
        // Lost-receipt recovery when offline successor already started: provisional A ("Check disk")
        // is stamped with predecessor B's generation 41 in real `ExecutionFence`, user defers Cancel
        // (including after hang-up) or Steer ("Only /var"), receipt is lost, and offline B (41)
        // finishes and A (42) starts.
        // `session.resume` reports `running = true`, gen 42, `pending = [started A]` (no `inflight`,
        // no queue). `ExecutionFence.resumed(42, turn: liveID)` preserves stale 41 on `liveID`.
        // Cover BOTH full replay (`turnHasEnded == true`, A buffered in `NextTurnHold`) AND
        // truncated replay (`turnHasEnded == false`, surviving `live` promoted via
        // `executionFence.promoted(42, turn: liveID)`): assert ZERO commands on 41 and EXACTLY ONE
        // command stamped with generation 42!
        enum ReplayMode { case fullReplay, truncatedReplay }
        for replayMode in [ReplayMode.fullReplay, .truncatedReplay] {
            for isSteer in [false, true] {
                for hangUpBeforeRecovery in [false, true] {
                    if isSteer && hangUpBeforeRecovery { continue }
                    var gatewayHeld = GatewayHeldQueue<String>()
                    var expectedFromGateway: [ExpectedGatewayTurn] = []
                    var promotedHeldTurns: [UUID: String] = [:]
                    var withdrawnHeldTokens: Set<UUID> = []
                    var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
                    var unconfirmedCancelledTurnIDs: Set<String> = []
                    var pendingAttachPromotion: VoiceHeldTurnCoordinator.PendingAttachPromotion<String>?
                    var control = VoiceTurnControl()
                    var executionFence = ExecutionFence()
                    var nextTurn = NextTurnHold<GatewayEvent>()
                    var bridge = LiveDelegationBridge()
                    let actions = FakeActions()
                    actions.onSubmit = { _, _ in
                        _ = control.beginSubmit(turnID: "live-prov-41", requiresGatewayReceipt: true)
                        return .started(turnID: "live-prov-41")
                    }
                    var stoppedCommands: [(turnID: String, generation: Int?)] = []
                    var dispatchedRedirects: [(turnID: String, generation: Int?, token: UUID, text: String)] = []

                    bridge.handleToolCall(
                        name: "ask_hermes", callID: "call-r17-ask",
                        arguments: .object(["request": .string("Check disk")]), actions: actions
                    )
                    actions.snapshot.liveTurnID = "live-prov-41"
                    // Predecessor B stamps gen 41 onto `live-prov-41`.
                    executionFence.event(41, turn: "live-prov-41")
                    #expect(executionFence.generation(for: "live-prov-41") == 41)

                    var steerToken: UUID?
                    if isSteer {
                        let tok = UUID()
                        steerToken = tok
                        let res = control.requestRedirect(
                            turnID: "live-prov-41", token: tok, text: "Only /var", aside: .live,
                            delegationID: "del-r17-2", currentLiveTurnID: "live-prov-41", isRemoteTurn: false,
                            promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                        )
                        #expect(res == .deferUntilConfirmed)
                    } else {
                        bridge.handleToolCall(name: "cancel_hermes", callID: "call-r17-cancel", arguments: nil, actions: actions)
                        let res = control.requestStop(
                            turnID: "live-prov-41",
                            currentLiveTurnID: "live-prov-41",
                            isRemoteTurn: false,
                            promotedVoiceTurnIDs: []
                        )
                        #expect(res == .deferUntilConfirmed)
                    }
                    if hangUpBeforeRecovery {
                        // Simulates `TalkSession.end()` clearing the bridge before reconnect.
                        bridge.reset()
                    }

                    // Offline: B (41) finishes and A (42) starts. Authority `session.resume` omits
                    // `inflight` and reports `pending = [started "Check disk"]` at gen 42.
                    let resumeA42: JSONValue = .object([
                        "running": .bool(true),
                        "execution_generation": .number(42),
                        "pending": .array([
                            .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                        ]),
                    ])
                    let runningPrompt = GatewayQueue.runningPrompt(in: resumeA42)
                    let queuedPrompts = GatewayQueue.queuedPrompts(in: resumeA42)
                    let resumedGen = resumeA42["execution_generation"]?.truncatedIntValue
                    #expect(runningPrompt == "Check disk")
                    #expect(queuedPrompts.isEmpty)
                    #expect(resumedGen == 42)

                    // Ordinary `ExecutionFence.resumed(42, turn: "live-prov-41")` preserves stale 41.
                    executionFence.resumed(resumedGen, turn: "live-prov-41")
                    #expect(executionFence.generation(for: "live-prov-41") == 41)

                    // Replay outcome after `applyCatchUp`:
                    var liveID: String? = "live-prov-41"
                    var liveIsFinished = false
                    if replayMode == .fullReplay {
                        liveIsFinished = true
                        let aStart = GatewayEvent(
                            type: "message.start", sessionID: "rt-1", seq: 30, payload: .object([:]),
                            replayEpoch: "ep-1", executionGeneration: 42
                        )
                        let heldA = nextTurn.holds(aStart, startsTurn: true, turnEnded: true)
                        #expect(heldA)
                    }

                    // Lost-receipt recovery MUST return `.repurposedPendingPromotion` (NOT confirm B@41!).
                    let lostAction = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                        liveID: "live-prov-41",
                        liveIsFinished: liveIsFinished,
                        turnGeneration: executionFence.generation(for: "live-prov-41"),
                        snapshotGeneration: resumedGen,
                        submittedPrompt: "Check disk",
                        itemLine: "Check disk",
                        itemText: "Check disk",
                        item: "Check disk",
                        isTextOnly: true,
                        after: 10,
                        isDelegatedVoice: true,
                        inflightUser: runningPrompt,
                        queuedHead: queuedPrompts.first,
                        queuedPrompts: queuedPrompts,
                        displayPrompts: queuedPrompts,
                        usesAuthorityPending: true,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        repurposedProvisionalTurns: &repurposedProvisionalTurns,
                        unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                        voiceTurnControl: &control
                    )
                    guard case .repurposedPendingPromotion(let heldToken, _, let pending, let droppedRedirects, _, _) = lostAction else {
                        Issue.record("Expected .repurposedPendingPromotion, got \(lostAction)")
                        return
                    }
                    #expect(droppedRedirects.isEmpty)
                    #expect(pending.executionGeneration == 42)
                    #expect(pending.promotedTokens == [heldToken])
                    pendingAttachPromotion = pending
                    // ZERO commands emitted on predecessor B@41!
                    #expect(stoppedCommands.isEmpty)
                    #expect(dispatchedRedirects.isEmpty)

                    switch replayMode {
                    case .fullReplay:
                        // `turnHasEnded == true`: do NOT call `applyPendingAttachPromotionIfLive()`;
                        // `finishBotTurn()` clears B and `releaseNextTurn()` starts A at gen 42!
                        liveID = nil
                        liveIsFinished = false
                        _ = control.clearLiveTurn()
                        let released = nextTurn.release()
                        #expect(released.count == 1)
                        let successorID = "live-A-42"
                        liveID = successorID
                        let canConsume = VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(
                            pendingAttachPromotion, for: released[0].executionGeneration
                        )
                        #expect(canConsume)
                        let pendingNow = try #require(pendingAttachPromotion)
                        pendingAttachPromotion = nil
                        let promo = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
                            pendingNow,
                            into: successorID,
                            promotedHeldTurns: &promotedHeldTurns,
                            withdrawnHeldTokens: &withdrawnHeldTokens
                        )
                        executionFence.resumed(released[0].executionGeneration, turn: successorID)
                        let ctrlA = control.beginRemoteTurn(
                            liveID: successorID,
                            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                            promotedTokensForLive: promo.promotedTokens
                        )
                        if ctrlA.shouldStopImmediately {
                            stoppedCommands.append((successorID, executionFence.generation(for: successorID)))
                        }
                        for deferred in ctrlA.redirectsToDispatch {
                            dispatchedRedirects.append((successorID, executionFence.generation(for: successorID), deferred.token, deferred.text))
                        }

                    case .truncatedReplay:
                        // `!turnHasEnded`: `applyPendingAttachPromotionIfLive()` promotes surviving
                        // `live` turn in place and updates `executionFence.promoted(42, turn: liveID)`!
                        let activeLiveID = try #require(liveID)
                        let pendingNow = try #require(pendingAttachPromotion)
                        pendingAttachPromotion = nil
                        let promo = VoiceHeldTurnCoordinator.consumePendingAttachPromotion(
                            pendingNow,
                            into: activeLiveID,
                            promotedHeldTurns: &promotedHeldTurns,
                            withdrawnHeldTokens: &withdrawnHeldTokens
                        )
                        executionFence.promoted(pendingNow.executionGeneration, turn: activeLiveID)
                        #expect(executionFence.generation(for: activeLiveID) == 42)
                        let ctrlA = control.beginRemoteTurn(
                            liveID: activeLiveID,
                            promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                            promotedTokensForLive: promo.promotedTokens
                        )
                        if ctrlA.shouldStopImmediately {
                            stoppedCommands.append((activeLiveID, executionFence.generation(for: activeLiveID)))
                        }
                        for deferred in ctrlA.redirectsToDispatch {
                            dispatchedRedirects.append((activeLiveID, executionFence.generation(for: activeLiveID), deferred.token, deferred.text))
                        }
                    }

                    // Assert ZERO commands on 41 and EXACTLY ONE command stamped with generation 42!
                    let expectedLiveID = replayMode == .fullReplay ? "live-A-42" : "live-prov-41"
                    #expect(promotedHeldTurns == [heldToken: expectedLiveID])
                    if let steerToken {
                        #expect(stoppedCommands.isEmpty)
                        #expect(dispatchedRedirects.count == 1)
                        #expect(dispatchedRedirects[0].turnID == expectedLiveID)
                        #expect(dispatchedRedirects[0].generation == 42)
                        #expect(dispatchedRedirects[0].token == steerToken)
                        #expect(dispatchedRedirects[0].text == "Only /var")
                    } else {
                        #expect(dispatchedRedirects.isEmpty)
                        #expect(stoppedCommands.count == 1)
                        #expect(stoppedCommands[0].turnID == expectedLiveID)
                        #expect(stoppedCommands[0].generation == 42)
                        let wireParams = try GatewaySocket.interruptParams(
                            sessionID: "rt-1", profile: nil, generation: stoppedCommands[0].generation, authority: true
                        )
                        #expect(wireParams["execution_generation"] == .number(42))
                        #expect(control.cancelledHeldTokens.isEmpty)
                    }
                }
            }
        }
    }

    @Test func lostReceiptLegacyUnnumberedCompletionDoesNotTransferControlToQueuedTurn() throws {
        // Legacy unnumbered replay: lost submit receipt with deferred Cancel and deferred Steer.
        // `attachGatewayChat()` captures `session.resume` showing A ("Check disk") running and
        // unrelated B ("Review billing") queued (no execution generations) BEFORE `events.since`
        // and `applyCatchUp`. Catch-up replay then completes A (`liveIsFinished = true`) and
        // buffers B's unnumbered `message.start` in `NextTurnHold`.
        // `reconcileLostReceiptRunning` MUST settle / fail closed with NO `pendingAttachPromotion`,
        // so when `finishBotTurn` + `releaseNextTurn` replays B, ZERO Cancel and ZERO Steer hit B!
        for isSteer in [false, true] {
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var promotedHeldTurns: [UUID: String] = [:]
            var withdrawnHeldTokens: Set<UUID> = []
            var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
            var unconfirmedCancelledTurnIDs: Set<String> = []
            let pendingAttachPromotion: VoiceHeldTurnCoordinator.PendingAttachPromotion<String>? = nil
            var control = VoiceTurnControl()
            var nextTurn = NextTurnHold<GatewayEvent>()
            var stoppedTurns: [String] = []
            var dispatchedRedirects: [(turnID: String, token: UUID, text: String)] = []

            var liveID: String? = "live-prov-A"
            var liveIsFinished = false
            var isFinishing = false
            _ = control.beginSubmit(turnID: "live-prov-A", requiresGatewayReceipt: true)

            var steerToken: UUID?
            if isSteer {
                let tok = UUID()
                steerToken = tok
                let res = control.requestRedirect(
                    turnID: "live-prov-A", token: tok, text: "Only /var", aside: .live,
                    delegationID: "del-legacy-1", currentLiveTurnID: liveID, isRemoteTurn: false,
                    promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                )
                #expect(res == .deferUntilConfirmed)
            } else {
                let res = control.requestStop(
                    turnID: "live-prov-A",
                    currentLiveTurnID: liveID,
                    isRemoteTurn: false,
                    promotedVoiceTurnIDs: []
                )
                #expect(res == .deferUntilConfirmed)
            }

            // 1. `attachGatewayChat()` runs BEFORE `events.since` / `applyCatchUp`: legacy
            // unnumbered `session.resume` shows A running and unrelated B queued.
            let legacyResume: JSONValue = .object([
                "running": .bool(true),
                "inflight": .object(["user": .string("Check disk"), "assistant": .string("")]),
                "queued": .object(["user": .string("Review billing")]),
            ])
            let runningPrompt = GatewayQueue.runningPrompt(in: legacyResume)
            let queuedPrompts = GatewayQueue.queuedPrompts(in: legacyResume)
            let resumedGen = legacyResume["execution_generation"]?.truncatedIntValue
            #expect(runningPrompt == "Check disk")
            #expect(queuedPrompts == ["Review billing"])
            #expect(resumedGen == nil)

            let attachPlan = VoiceHeldTurnCoordinator.planAttach(
                running: true,
                hasLive: liveID != nil,
                inflightUser: runningPrompt,
                rawQueuedHead: queuedPrompts.first,
                rawQueuedPrompts: queuedPrompts,
                gatewayHeld: gatewayHeld
            )
            #expect(attachPlan == .reconcileOnly)
            _ = VoiceHeldTurnCoordinator.reconcileAttachedQueue(
                rawHead: queuedPrompts.first,
                displayHead: queuedPrompts.first,
                rawQueuedPrompts: queuedPrompts,
                displayPrompts: queuedPrompts,
                usesAuthorityPending: false,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway
            )
            var gatewayQueueUncertain = VoiceHeldTurnCoordinator.keepsQueueUncertainAfterAttach(
                plan: attachPlan,
                running: true,
                hasLive: liveID != nil,
                hasHeld: !gatewayHeld.isEmpty
            )
            #expect(gatewayQueueUncertain)

            // 2. `events.since` + `applyCatchUp`: A finishes and B's unnumbered `message.start`
            // is buffered in `NextTurnHold`.
            liveIsFinished = true
            let bStart = GatewayEvent(
                type: "message.start", sessionID: "rt-legacy", seq: 15, payload: .object([:]),
                replayEpoch: "ep-1", executionGeneration: nil
            )
            let heldB = nextTurn.holds(bStart, startsTurn: true, turnEnded: liveIsFinished || isFinishing)
            #expect(heldB)

            // 3. `reconcileLostReceiptRunning` combines the earlier resume snapshot with
            // `liveIsFinished = true` and NO generations -> MUST fail closed with NO pending promotion!
            let lostAction = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                liveID: "live-prov-A",
                liveIsFinished: liveIsFinished,
                turnGeneration: nil,
                snapshotGeneration: resumedGen,
                submittedPrompt: "Check disk",
                itemLine: "Check disk",
                itemText: "Check disk",
                item: "Check disk",
                isTextOnly: true,
                after: 10,
                isDelegatedVoice: true,
                inflightUser: runningPrompt,
                queuedHead: queuedPrompts.first,
                queuedPrompts: queuedPrompts,
                displayPrompts: queuedPrompts,
                usesAuthorityPending: false,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                repurposedProvisionalTurns: &repurposedProvisionalTurns,
                unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                voiceTurnControl: &control
            )
            guard case .failedClosed(let hadDeferredStop, let droppedRedirects) = lostAction else {
                Issue.record("Expected .failedClosed on ambiguous unnumbered completion, got \(lostAction)")
                return
            }
            if let steerToken {
                #expect(!hadDeferredStop)
                #expect(droppedRedirects == [steerToken])
            } else {
                #expect(hadDeferredStop)
                #expect(unconfirmedCancelledTurnIDs == ["live-prov-A"])
                #expect(droppedRedirects.isEmpty)
            }
            #expect(pendingAttachPromotion == nil)
            #expect(repurposedProvisionalTurns.isEmpty)
            #expect(control.cancelledHeldTokens.isEmpty)

            // 4. `finishBotTurn()` clears A and `releaseNextTurn()` replays buffered B start.
            liveID = nil
            liveIsFinished = false
            isFinishing = false
            _ = control.clearLiveTurn()
            let released = nextTurn.release()
            #expect(released.count == 1)

            let bLiveID = "live-B-unnumbered"
            liveID = bLiveID
            let canConsumePending = VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(
                pendingAttachPromotion, for: released[0].executionGeneration
            )
            #expect(!canConsumePending)
            let promoBStart = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: bLiveID,
                promoteExpected: !gatewayQueueUncertain && (pendingAttachPromotion == nil || canConsumePending),
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            let ctrlBStart = control.beginRemoteTurn(
                liveID: bLiveID,
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                promotedTokensForLive: promoBStart.promotedTokens
            )
            if ctrlBStart.shouldStopImmediately { stoppedTurns.append(bLiveID) }
            for d in ctrlBStart.redirectsToDispatch { dispatchedRedirects.append((bLiveID, d.token, d.text)) }

            // Even after `readRemoteTurn()` identifies B ("Review billing"), ZERO Cancel/Steer hits B!
            let readB = VoiceHeldTurnCoordinator.reconcileRemoteTurnRead(
                liveTurnID: bLiveID,
                inflightUser: "Review billing",
                rawQueuedHead: nil,
                displayHead: nil,
                rawQueuedPrompts: [],
                displayPrompts: [],
                usesAuthorityPending: false,
                hasQueueInfo: false,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            if case .promoted(let promoBRead, let keepUncertain, _) = readB {
                gatewayQueueUncertain = keepUncertain
                let ctrlBRead = control.beginRemoteTurn(
                    liveID: bLiveID,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: promoBRead.promotedTokens
                )
                if ctrlBRead.shouldStopImmediately { stoppedTurns.append(bLiveID) }
                for d in ctrlBRead.redirectsToDispatch { dispatchedRedirects.append((bLiveID, d.token, d.text)) }
            }
            #expect(stoppedTurns.isEmpty)
            #expect(dispatchedRedirects.isEmpty)
            #expect(promotedHeldTurns.isEmpty)
            #expect(pendingAttachPromotion == nil)
            #expect(!control.canControl(
                turnID: bLiveID,
                currentLiveTurnID: liveID,
                isRemoteTurn: true,
                promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
            ))
        }
    }

    @Test func lostReceiptSameGenerationCompletionWithoutSuccessorDoesNotRecreateTurn() {
        // Same-generation completion (`turnGeneration == 41`, `snapshotGeneration == 41`) with
        // `liveIsFinished == true` after catch-up replay and NO buffered successor in `NextTurnHold`:
        // BOTH `reconcileLostReceiptRunning` and `reconcileAuthorityAdmission` MUST settle cleanly
        // with NO `pendingAttachPromotion`, so `releaseNextTurn` (`if live == nil, let pending = ...`)
        // cannot recreate A and ZERO Cancel or Steer fires!
        enum Path { case lostReceipt, authorityAdmitted }
        for path in [Path.lostReceipt, .authorityAdmitted] {
            for isSteer in [false, true] {
                var gatewayHeld = GatewayHeldQueue<String>()
                var expectedFromGateway: [ExpectedGatewayTurn] = []
                var repurposedProvisionalTurns: [String: LiveDelegationBridge.RepurposedProvisionalTurn] = [:]
                var unconfirmedCancelledTurnIDs: Set<String> = []
                let pendingAttachPromotion: VoiceHeldTurnCoordinator.PendingAttachPromotion<String>? = nil
                var control = VoiceTurnControl()
                var executionFence = ExecutionFence()
                let nextTurn = NextTurnHold<GatewayEvent>()

                var liveID: String? = "live-prov-41"
                _ = control.beginSubmit(turnID: "live-prov-41", requiresGatewayReceipt: true)
                executionFence.event(41, turn: "live-prov-41")
                #expect(executionFence.generation(for: "live-prov-41") == 41)

                var steerToken: UUID?
                if isSteer {
                    let tok = UUID()
                    steerToken = tok
                    let res = control.requestRedirect(
                        turnID: "live-prov-41", token: tok, text: "Only /var", aside: .live,
                        delegationID: "del-samegen", currentLiveTurnID: liveID, isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    #expect(res == .deferUntilConfirmed)
                } else {
                    let res = control.requestStop(
                        turnID: "live-prov-41",
                        currentLiveTurnID: liveID,
                        isRemoteTurn: false,
                        promotedVoiceTurnIDs: []
                    )
                    #expect(res == .deferUntilConfirmed)
                }

                // Catch-up replay finishes turn A at gen 41 with NO successor buffered.
                let liveIsFinished = true
                let snapshot41: JSONValue = .object([
                    "running": .bool(true),
                    "execution_generation": .number(41),
                    "pending": .array([
                        .object(["status": .string("started"), "text": .string("Check disk"), "steering": .bool(false)]),
                    ]),
                ])

                switch path {
                case .lostReceipt:
                    let action = VoiceHeldTurnCoordinator.reconcileLostReceiptRunning(
                        liveID: "live-prov-41",
                        liveIsFinished: liveIsFinished,
                        turnGeneration: executionFence.generation(for: "live-prov-41"),
                        snapshotGeneration: snapshot41["execution_generation"]?.truncatedIntValue,
                        submittedPrompt: "Check disk",
                        itemLine: "Check disk",
                        itemText: "Check disk",
                        item: "Check disk",
                        isTextOnly: true,
                        after: 10,
                        isDelegatedVoice: true,
                        inflightUser: GatewayQueue.runningPrompt(in: snapshot41),
                        queuedHead: nil,
                        queuedPrompts: [],
                        displayPrompts: [],
                        usesAuthorityPending: true,
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        repurposedProvisionalTurns: &repurposedProvisionalTurns,
                        unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                        voiceTurnControl: &control
                    )
                    guard case .failedClosed(let hadDeferredStop, let droppedRedirects) = action else {
                        Issue.record("Expected .failedClosed on same-generation completion, got \(action)")
                        return
                    }
                    if let steerToken {
                        #expect(!hadDeferredStop)
                        #expect(droppedRedirects == [steerToken])
                    } else {
                        #expect(hadDeferredStop)
                        #expect(droppedRedirects.isEmpty)
                    }

                case .authorityAdmitted:
                    let action = VoiceHeldTurnCoordinator.reconcileAuthorityAdmission(
                        liveID: "live-prov-41",
                        liveIsFinished: liveIsFinished,
                        turnGeneration: executionFence.generation(for: "live-prov-41"),
                        submittedPrompt: "Check disk",
                        itemLine: "Check disk",
                        itemText: "Check disk",
                        item: "Check disk",
                        isTextOnly: true,
                        after: 10,
                        snapshot: snapshot41,
                        displayPrompts: [],
                        gatewayHeld: &gatewayHeld,
                        expectedFromGateway: &expectedFromGateway,
                        repurposedProvisionalTurns: &repurposedProvisionalTurns,
                        unconfirmedCancelledTurnIDs: &unconfirmedCancelledTurnIDs,
                        voiceTurnControl: &control
                    )
                    guard case .failedClosed(let hadDeferredStop, let droppedRedirects) = action else {
                        Issue.record("Expected .failedClosed on same-generation completion, got \(action)")
                        return
                    }
                    if let steerToken {
                        #expect(!hadDeferredStop)
                        #expect(droppedRedirects == [steerToken])
                    } else {
                        #expect(hadDeferredStop)
                        #expect(droppedRedirects.isEmpty)
                    }
                }

                // `finishBotTurn()` clears `live` and calls `releaseNextTurn()`: no buffered events
                // and `pendingAttachPromotion == nil`, so `live` stays `nil` (A is NEVER recreated)
                // and ZERO Cancel or Steer fires!
                liveID = nil
                _ = control.clearLiveTurn()
                #expect(!nextTurn.isHolding)
                #expect(pendingAttachPromotion == nil)
                if liveID == nil, pendingAttachPromotion != nil {
                    liveID = "recreated-bug"
                }
                #expect(liveID == nil)
                #expect(repurposedProvisionalTurns.isEmpty)
                #expect(control.cancelledHeldTokens.isEmpty)
            }
        }
    }

    @Test func pendingAttachPromotionRequiresMatchingGenerationOrReadVerification() {
        // 1. Direct contract of `canConsumePendingAttachPromotion(_:for:)`:
        // - Numbered pending requires exact matching incoming generation (nil returns false!).
        // - Unnumbered pending ALWAYS returns false at `beginRemoteTurn` so `readRemoteTurn()`
        //   must positively verify prompt identity before transferring Cancel or Steer.
        let tok = UUID()
        let entry = GatewayHeldQueue<String>.Entry(
            line: "Check disk", item: "Check disk", isTextOnly: true, isOwn: true, voiceRedirectToken: tok
        )
        let numberedPending = VoiceHeldTurnCoordinator.PendingAttachPromotion<String>(
            entries: [entry], after: 10, steers: [], held: ["Check disk"], promotedTokens: [tok], executionGeneration: 42
        )
        let unnumberedPending = VoiceHeldTurnCoordinator.PendingAttachPromotion<String>(
            entries: [entry], after: 10, steers: [], held: ["Check disk"], promotedTokens: [tok], executionGeneration: nil
        )
        let nilPending: VoiceHeldTurnCoordinator.PendingAttachPromotion<String>? = nil

        #expect(VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(numberedPending, for: 42))
        #expect(!VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(numberedPending, for: 41))
        #expect(!VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(numberedPending, for: nil))
        #expect(!VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(unnumberedPending, for: nil))
        #expect(!VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(unnumberedPending, for: 42))
        #expect(!VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(nilPending, for: 42))

        // 2. End-to-end legacy unnumbered `reserveProvenHeadForLiveAttach` reconnect:
        // When `beginRemoteTurn(executionGeneration: nil)` runs after replay settles predecessor P,
        // ZERO Cancel/Steer dispatches before `readRemoteTurn()` verifies identity:
        // - If `readRemoteTurn()` sees "Check disk" -> promotes and dispatches Cancel/Steer.
        // - If `readRemoteTurn()` sees unrelated "Review billing" -> drops pending promotion and
        //   dispatches ZERO Cancel/Steer to "Review billing".
        for readMatchesAsk in [true, false] {
            for isSteer in [false, true] {
                var gatewayHeld = GatewayHeldQueue<String>()
                var expectedFromGateway: [ExpectedGatewayTurn] = []
                var promotedHeldTurns: [UUID: String] = [:]
                var withdrawnHeldTokens: Set<UUID> = []
                var control = VoiceTurnControl()
                let heldToken = UUID()
                var steerToken: UUID?

                if isSteer {
                    _ = control.beginSubmit(turnID: "live-prov-leg", requiresGatewayReceipt: true)
                    let sTok = UUID()
                    steerToken = sTok
                    _ = control.requestRedirect(
                        turnID: "live-prov-leg", token: sTok, text: "Only /var", aside: .live,
                        delegationID: "del-leg", currentLiveTurnID: "live-prov-leg", isRemoteTurn: false,
                        promotedVoiceTurnIDs: [], isWorking: true, isStopping: false, waitsForChat: false
                    )
                    _ = control.repurposeProvisional(turnID: "live-prov-leg", heldToken: heldToken)
                } else {
                    _ = control.markHeldTokenCancelled(heldToken)
                }
                gatewayHeld.hold("Check disk", item: "Check disk", isTextOnly: true, after: 10, voiceRedirectToken: heldToken)
                expectedFromGateway.append(ExpectedGatewayTurn(text: "Check disk", kind: .fromQueue, voiceRedirectToken: heldToken))

                // Legacy unnumbered reconnect while predecessor P is still live locally:
                let plan = VoiceHeldTurnCoordinator.planAttach(
                    running: true,
                    hasLive: true,
                    inflightUser: "Check disk",
                    rawQueuedHead: nil,
                    gatewayHeld: gatewayHeld
                )
                #expect(plan == .preserveProvenHeadOnLiveAttach)
                var pending = VoiceHeldTurnCoordinator.reserveProvenHeadForLiveAttach(
                    executionGeneration: nil,
                    gatewayHeld: &gatewayHeld,
                    expectedFromGateway: &expectedFromGateway
                )
                #expect(pending?.executionGeneration == nil)
                #expect(pending?.promotedTokens == [heldToken])

                // Predecessor P finishes; an unnumbered `message.start` starts a remote turn:
                // `canConsumePendingAttachPromotion` MUST refuse blind consumption!
                let liveID = readMatchesAsk ? "live-verified-A" : "live-unrelated-B"
                let canConsume = VoiceHeldTurnCoordinator.canConsumePendingAttachPromotion(pending, for: nil)
                #expect(!canConsume)
                let preReadControl = control.beginRemoteTurn(
                    liveID: liveID,
                    promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                    promotedTokensForLive: []
                )
                #expect(!preReadControl.shouldStopImmediately)
                #expect(preReadControl.redirectsToDispatch.isEmpty)

                // Now `readRemoteTurn()` returns the fresh `inflight.user`:
                let readResult = VoiceHeldTurnCoordinator.reconcilePendingAttachPromotionOnRead(
                    pending: &pending,
                    liveTurnID: liveID,
                    inflightUser: readMatchesAsk ? "Check disk" : "Review billing",
                    rawQueuedPrompts: [],
                    snapshotGeneration: nil,
                    promotedHeldTurns: &promotedHeldTurns,
                    withdrawnHeldTokens: &withdrawnHeldTokens
                )
                #expect(pending == nil)
                if readMatchesAsk {
                    guard case .promoted(let promoted) = readResult else {
                        Issue.record("Expected .promoted after read verification, got \(readResult)")
                        return
                    }
                    #expect(promoted.promotedTokens == [heldToken])
                    #expect(promotedHeldTurns == [heldToken: liveID])
                    let postReadControl = control.beginRemoteTurn(
                        liveID: liveID,
                        promotedVoiceTurnIDs: Set(promotedHeldTurns.values),
                        promotedTokensForLive: promoted.promotedTokens
                    )
                    if let steerToken {
                        #expect(!postReadControl.shouldStopImmediately)
                        #expect(postReadControl.redirectsToDispatch.map(\.token) == [steerToken])
                    } else {
                        #expect(postReadControl.shouldStopImmediately)
                        #expect(postReadControl.redirectsToDispatch.isEmpty)
                    }
                } else {
                    guard case .dropped(let dropped) = readResult else {
                        Issue.record("Expected .dropped when unrelated B is running, got \(readResult)")
                        return
                    }
                    #expect(dropped.entries.map(\.voiceRedirectToken) == [heldToken])
                    #expect(promotedHeldTurns.isEmpty)
                    #expect(!control.canControl(
                        turnID: liveID,
                        currentLiveTurnID: liveID,
                        isRemoteTurn: true,
                        promotedVoiceTurnIDs: Set(promotedHeldTurns.values)
                    ))
                }
            }
        }
    }

    @Test func legacyVoiceInterruptRevalidatesAfterSuspendedSocketAndBufferedReplay() async {
        // Reproduces the buffered replay race on a legacy socket (`sessionAuthority == false`):
        // P finishes while a cancelled voice ask A is held via `.queuedBehindTurn`. While finishTurn
        // awaits stored rows, `NextTurnHold` buffers `A.start`, `A.complete`, `idle`, and unrelated
        // `B.start`. `releaseNextTurn` synchronously promotes A and schedules `stopBotTurn`'s Task
        // (`LiveInterruptDispatcher.dispatch`), then replays `A.complete`, `idle`, `B.start` before
        // socket acquisition finishes (or before the Task runs).
        // Asserts 0 `session.interrupt` frames once A ends, and 1 frame while A remains live.
        actor SocketHarness {
            var continuation: CheckedContinuation<String, any Error>?
            var generationCalls = 0
            var sendCalls = 0

            func acquireSocket() async throws -> String {
                try await withCheckedThrowingContinuation { cont in
                    continuation = cont
                }
            }

            func isWaiting() -> Bool { continuation != nil }

            func resumeSocket() {
                continuation?.resume(returning: "legacy-socket")
                continuation = nil
            }

            func noteGeneration() -> Int? {
                generationCalls += 1
                return nil
            }

            func noteSend() -> Bool {
                sendCalls += 1
                return false
            }
        }

        final class LiveStateBox: @unchecked Sendable {
            var currentLiveTurnID: String?
            var currentLiveIsFinished = false
            var turnHasEnded = false
            var currentRuntime: String? = "rt-legacy"
            var isRemoteTurn = false
            var promotedHeldTurns: [UUID: String] = [:]
            var control = VoiceTurnControl()
        }

        enum Scenario {
            case endedWhileSocketSuspended
            case endedBeforeTaskRan
            case stillLiveWhenSocketResumes
        }

        for scenario in [Scenario.endedWhileSocketSuspended, .endedBeforeTaskRan, .stillLiveWhenSocketResumes] {
            let socketHarness = SocketHarness()
            let state = LiveStateBox()
            var gatewayHeld = GatewayHeldQueue<String>()
            var expectedFromGateway: [ExpectedGatewayTurn] = []
            var withdrawnHeldTokens: Set<UUID> = []
            var nextTurn = NextTurnHold<GatewayEvent>()

            // P is running locally; voice ask A was held via `.queuedBehindTurn` and cancelled.
            let heldToken = UUID()
            gatewayHeld.hold(
                "Check disk", item: "Check disk", isTextOnly: true,
                after: 10, voiceRedirectToken: heldToken
            )
            expectedFromGateway.append(ExpectedGatewayTurn(
                text: "Check disk", kind: .fromQueue, voiceRedirectToken: heldToken
            ))
            _ = state.control.markHeldTokenCancelled(heldToken)

            // P finishes; while awaiting stored rows, NextTurnHold buffers A.start, A.complete,
            // idle, and unrelated B.start.
            let aStart = GatewayEvent(type: "message.start", sessionID: "rt-legacy", seq: 20, payload: .object([:]))
            let aComplete = GatewayEvent(type: "message.complete", sessionID: "rt-legacy", seq: 21, payload: .object([:]))
            let idle = GatewayEvent(type: "session.idle", sessionID: "rt-legacy", seq: 22, payload: .object([:]))
            let bStart = GatewayEvent(type: "message.start", sessionID: "rt-legacy", seq: 23, payload: .object([:]))

            let heldAStart = nextTurn.holds(aStart, startsTurn: true, turnEnded: true)
            let heldAComplete = nextTurn.holds(aComplete, startsTurn: false, turnEnded: true)
            let heldIdle = nextTurn.holds(idle, startsTurn: false, turnEnded: true)
            let heldBStart = nextTurn.holds(bStart, startsTurn: true, turnEnded: true)
            #expect(heldAStart && heldAComplete && heldIdle && heldBStart)

            let released = nextTurn.release()
            #expect(released.count == 4)

            // Replay A.start -> synchronously promotes A and asks to stop immediately.
            let turnAID = "live-A"
            state.currentLiveTurnID = turnAID
            state.currentLiveIsFinished = false
            state.turnHasEnded = false
            state.isRemoteTurn = true
            let promoA = VoiceHeldTurnCoordinator.takeExpectedForRemoteTurn(
                liveTurnID: turnAID,
                promoteExpected: true,
                gatewayHeld: &gatewayHeld,
                expectedFromGateway: &expectedFromGateway,
                promotedHeldTurns: &state.promotedHeldTurns,
                withdrawnHeldTokens: &withdrawnHeldTokens
            )
            let remoteControlA = state.control.beginRemoteTurn(
                liveID: turnAID,
                promotedVoiceTurnIDs: Set(state.promotedHeldTurns.values),
                promotedTokensForLive: promoA.promotedTokens
            )
            #expect(remoteControlA.shouldStopImmediately)

            let finishAAndStartB: () -> Void = {
                // A.complete
                state.currentLiveIsFinished = true
                state.turnHasEnded = true
                // idle -> finishBotTurn
                state.currentLiveTurnID = nil
                state.currentLiveIsFinished = false
                state.turnHasEnded = false
                state.isRemoteTurn = false
                _ = state.control.clearLiveTurn()
                // B.start -> unrelated remote turn
                let turnBID = "live-B"
                state.currentLiveTurnID = turnBID
                state.isRemoteTurn = true
                _ = state.control.beginRemoteTurn(
                    liveID: turnBID,
                    promotedVoiceTurnIDs: Set(state.promotedHeldTurns.values),
                    promotedTokensForLive: []
                )
            }

            if scenario == .endedBeforeTaskRan {
                finishAAndStartB()
            }

            let dispatchTask = Task {
                try await LiveInterruptDispatcher.dispatch(
                    acquireSocket: { try await socketHarness.acquireSocket() },
                    sessionAuthority: { _ in false },
                    generation: { await socketHarness.noteGeneration() },
                    validateBeforeSend: {
                        LiveInterruptDispatcher.canDispatchVoiceStop(
                            turnID: turnAID,
                            currentLiveTurnID: state.currentLiveTurnID,
                            currentLiveIsFinished: state.currentLiveIsFinished,
                            turnHasEnded: state.turnHasEnded,
                            expectedRuntime: "rt-legacy",
                            currentRuntime: state.currentRuntime,
                            isRemoteTurn: state.isRemoteTurn,
                            promotedVoiceTurnIDs: Set(state.promotedHeldTurns.values),
                            voiceTurnControl: state.control
                        )
                    },
                    send: { _, _ in
                        await socketHarness.noteSend()
                    }
                )
            }

            switch scenario {
            case .endedBeforeTaskRan:
                do {
                    _ = try await dispatchTask.value
                    Issue.record("Expected CancellationError when A ended before stopBotTurn Task ran")
                } catch is CancellationError {
                    // Expected.
                } catch {
                    Issue.record("Unexpected error: \(error)")
                }
                #expect(await socketHarness.sendCalls == 0)
                #expect(await socketHarness.generationCalls == 0)

            case .endedWhileSocketSuspended:
                while await !socketHarness.isWaiting() {
                    await Task.yield()
                }
                finishAAndStartB()
                await socketHarness.resumeSocket()
                do {
                    _ = try await dispatchTask.value
                    Issue.record("Expected CancellationError when A ended while socket acquisition suspended")
                } catch is CancellationError {
                    // Expected.
                } catch {
                    Issue.record("Unexpected error: \(error)")
                }
                #expect(await socketHarness.sendCalls == 0)
                #expect(await socketHarness.generationCalls == 0)

            case .stillLiveWhenSocketResumes:
                while await !socketHarness.isWaiting() {
                    await Task.yield()
                }
                await socketHarness.resumeSocket()
                do {
                    let authority = try await dispatchTask.value
                    #expect(!authority)
                } catch {
                    Issue.record("Expected legacy interrupt to send while A stays live, got \(error)")
                }
                #expect(await socketHarness.sendCalls == 1)
                #expect(await socketHarness.generationCalls == 0)
            }
        }
    }

    @Test func liveApprovalDecisionPathRequiresExplicitAffirmativePhrases() {
        // Exercises the exact live approval decision path (`LiveApprovalGate` +
        // `SpokenAnswers.approval`, mirroring `TalkSession.handleLiveSpokenApproval`) with an
        // eligible plain approval card visible for >= 2 s.
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        func runUtterance(
            _ words: String,
            choices: [ApprovalChoice] = [.once, .session, .always, .deny]
        ) -> (parsed: SpokenAnswers.Approval, sent: [(requestID: String, choice: ApprovalChoice)]) {
            let request = ApprovalRequest(
                requestID: "srq-live-42",
                command: "make release",
                description: "Run the release build",
                choices: choices
            )
            var gate = LiveApprovalGate()
            gate.setCallActive(true)
            gate.updatePresentation(
                LiveApprovalGate.Presentation(
                    requestID: "srq-live-42",
                    isFlagged: false,
                    visibleCommand: "make release",
                    commandOverflows: false,
                    isForegroundVisible: true
                ),
                now: baseDate
            )
            let afterReading = baseDate.addingTimeInterval(LiveApprovalGate.minimumReadingDelay + 0.5)
            let utteranceID: UInt64 = 1
            gate.noteSpeechStarted(utteranceID: utteranceID, now: afterReading)

            var sent: [(requestID: String, choice: ApprovalChoice)] = []
            #expect(gate.canSpeakApproval(id: "srq-live-42"))
            let parsed = SpokenAnswers.approval(
                words, for: request, shownFor: LiveApprovalGate.minimumReadingDelay
            )
            switch parsed {
            case .allow(let choice):
                if let verifiedID = gate.consumeApprovalDecision(
                    .allow, source: .userSpeech, utteranceID: utteranceID, now: afterReading.addingTimeInterval(0.3)
                ) {
                    sent.append((verifiedID, choice))
                }
            case .deny:
                if let verifiedID = gate.consumeApprovalDecision(
                    .deny, source: .userSpeech, utteranceID: utteranceID, now: afterReading.addingTimeInterval(0.3)
                ) {
                    sent.append((verifiedID, .deny))
                }
            case .needsTap, .tooSoon, .notUnderstood:
                break
            }
            return (parsed, sent)
        }

        // Non-answers / questions must never send an approval response.
        let question = runUtterance("Allow what in this chat?")
        #expect(question.parsed == .notUnderstood)
        #expect(question.sent.isEmpty)

        let stall = runUtterance("Allow me a moment")
        #expect(stall.parsed == .notUnderstood)
        #expect(stall.sent.isEmpty)

        let chatQuestion = runUtterance("Allow in this chat?")
        #expect(chatQuestion.parsed == .notUnderstood)
        #expect(chatQuestion.sent.isEmpty)

        // Explicit answers still dispatch the exact verified choice.
        let yes = runUtterance("yes")
        #expect(yes.parsed == .allow(.once))
        #expect(yes.sent.count == 1)
        #expect(yes.sent.first?.requestID == "srq-live-42")
        #expect(yes.sent.first?.choice == .once)

        let no = runUtterance("no")
        #expect(no.parsed == .deny)
        #expect(no.sent.count == 1)
        #expect(no.sent.first?.requestID == "srq-live-42")
        #expect(no.sent.first?.choice == .deny)

        let sessionAllow = runUtterance("allow in this chat")
        #expect(sessionAllow.parsed == .allow(.session))
        #expect(sessionAllow.sent.count == 1)
        #expect(sessionAllow.sent.first?.requestID == "srq-live-42")
        #expect(sessionAllow.sent.first?.choice == .session)

        let sessionFallback = runUtterance("allow in this chat", choices: [.once, .deny])
        #expect(sessionFallback.parsed == .allow(.once))
        #expect(sessionFallback.sent.count == 1)
        #expect(sessionFallback.sent.first?.requestID == "srq-live-42")
        #expect(sessionFallback.sent.first?.choice == .once)
    }

    @Test func voiceConfigPatchBuildsNestedPutConfigObjects() {
        #expect(
            VoiceConfigPatch.partial(key: "voice.voice_chat_mode", value: .string("grok-live"))
                == .object(["voice": .object(["voice_chat_mode": .string("grok-live")])])
        )
        #expect(
            VoiceConfigPatch.partial(key: "voice.gpt_live.voice", value: .string("cedar"))
                == .object(["voice": .object(["gpt_live": .object(["voice": .string("cedar")])])])
        )
        #expect(
            VoiceConfigPatch.partial(key: "voice.grok_live.auth", value: .string("api_key"))
                == .object(["voice": .object(["grok_live": .object(["auth": .string("api_key")])])])
        )
        #expect(
            VoiceConfigPatch.partial(key: "voice.gemini_live.google_search", value: .bool(true))
                == .object(["voice": .object(["gemini_live": .object(["google_search": .bool(true)])])])
        )
        #expect(
            VoiceConfigPatch.partial(key: "voice.gpt_live.api_key", value: .string("sk-live"))
                == .object(["voice": .object(["gpt_live": .object(["api_key": .string("sk-live")])])])
        )
    }

    @Test func voiceConfigPatchRejectsInvalidPaths() {
        #expect(VoiceConfigPatch.partial(key: "", value: .string("x")) == nil)
        #expect(VoiceConfigPatch.partial(key: "voice", value: .string("x")) == nil)
        #expect(VoiceConfigPatch.partial(key: "voice.", value: .string("x")) == nil)
        #expect(VoiceConfigPatch.partial(key: "voice..voice", value: .string("x")) == nil)
        #expect(VoiceConfigPatch.partial(key: "tts.provider", value: .string("openai")) == nil)
    }
}
