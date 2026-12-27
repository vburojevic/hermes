import Foundation
import Synchronization
import Testing
@testable import HermesKit

/// Bot Mode gets out of "Sign-in needed" once the backend takes its sign-in again
/// (`docs/setup.md` §4.1): a refusal that passes, a network that drops halfway or a page that
/// isn't Hermes's never leaves a sign-in the backend would accept refused for good. Real loopback
/// servers, like `BackendRefreshRetryTests`.
@Suite("Bot Mode recovers from a refused sign-in", .timeLimit(.minutes(1)))
struct BotModeRecoveryTests {
    private static let cookies = ["hermes_session_at": "access", "hermes_session_rt": "refresh"]

    /// `hermes serve` restarted twice: the token read after the first restart was never answered
    /// for, so its refusal after the second is one more changed token, not a refused sign-in.
    @Test(arguments: [false, true])
    func aRetryTheNetworkCutOffStillReadsTheNextToken(socket: Bool) async throws {
        let token = Mutex("second")
        let server = try await LoopbackServer.start(answeringHeads: { line, head, _ in
            let current = token.withLock { $0 }
            if line.hasPrefix("GET / ") { return Self.page(token: current) }
            guard line.contains(current) || head.contains(current) else { return socket ? Self.refusedSocket : Self.unauthorized }
            // The retry reaches a backend that is going down again.
            if current == "second" { return socket ? .webSocketFrames([.close(1001)]) : .page(500, "text/plain", Data("Stopping".utf8)) }
            return socket ? Self.openSocket : Self.sessions
        })
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL, credential: .sessionToken("first"), rereadsSessionToken: true, localTokenProvider: nil)

        await #expect(throws: (any Error).self) { try await Self.call(client, socket: socket) }
        #expect(await client.isRefused == false)

        token.withLock { $0 = "third" }
        try await Self.call(client, socket: socket)
        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("third"))
    }

    /// A refused session's 401 clears its cookies, as for a browser. The app keeps them: the
    /// backend may take them again (it came back with its own signing secret), and Retry has
    /// nothing else to send.
    @Test func aRefusalNeverErasesTheSavedPasswordSignIn() async throws {
        let refuses = Mutex(true)
        let server = try await LoopbackServer.start(answeringHeads: { _, head, _ in
            if refuses.withLock({ $0 }) || !head.contains("hermes_session_rt=refresh") {
                return .json(401, headers: [
                    "Set-Cookie: hermes_session_at=; Path=/; Max-Age=0", "Set-Cookie: hermes_session_rt=; Path=/; Max-Age=0",
                ], #"{"error":"session_expired","detail":"Unauthorized"}"#)
            }
            return Self.sessions
        })
        defer { server.stop() }
        let saved = Mutex<[BackendCredential]>([])
        let client = BackendClient(
            baseURL: server.baseURL, credential: .cookies(Self.cookies),
            onCredentialChange: { credential in saved.withLock { $0.append(credential) } }, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.signInRequired) { _ = try await client.recentSessions(profile: nil) }
        #expect(await client.isRefused)
        #expect(await client.credential == .cookies(Self.cookies))
        #expect(saved.withLock { $0 }.isEmpty, "Nothing written over the saved sign-in")

        refuses.withLock { $0 = false }
        await client.allowRequests()
        _ = try await client.recentSessions(profile: nil)
        #expect(await client.isRefused == false)
    }

    /// A refreshed session's cookies are still kept, from any answer that isn't a refusal.
    @Test func aRefreshedPasswordSignInIsStillSaved() async throws {
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in
            .json(200, headers: ["Set-Cookie: hermes_session_at=renewed; Path=/; Max-Age=3600"], #"{"sessions":[]}"#)
        })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .cookies(Self.cookies), localTokenProvider: nil)

        _ = try await client.recentSessions(profile: nil)
        #expect(await client.credential == .cookies(["hermes_session_at": "renewed", "hermes_session_rt": "refresh"]))
    }

    /// A page some other server gives for a socket ticket (a Wi-Fi sign-in page) refuses nothing.
    @Test func aPageInPlaceOfATicketIsNoRefusal() async throws {
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in Self.page(token: nil) })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .cookies(Self.cookies), localTokenProvider: nil)

        let error = await #expect(throws: (any Error).self) { try await Self.call(client, socket: true) }
        #expect((error as? BackendClient.Failure) != .signInRequired)
        #expect(await client.isRefused == false)
        #expect(Problem.of(try #require(error), in: .init(place: .backend)).emphasis != .needsYou)
    }

    /// Only Hermes can withhold its token. A page without one from anything else, while its
    /// `/api/status` isn't there, says nothing about the sign-in, saved or not.
    @Test(arguments: [nil, .sessionToken("first")] as [BackendCredential?])
    func aPageThatIsNotHermessWithholdsNoToken(credential: BackendCredential?) async throws {
        let away = Mutex(true)
        let server = try await LoopbackServer.start(answeringHeads: { line, head, _ in
            if away.withLock({ $0 }) {
                return line.hasPrefix("GET / ") || line.contains("/api/status") ? Self.page(token: nil) : Self.unauthorized
            }
            if line.hasPrefix("GET / ") { return Self.page(token: "second") }
            return head.contains("second") ? Self.sessions : Self.unauthorized
        })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: credential, rereadsSessionToken: true, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.notHermes) {
            if credential == nil { _ = try await client.discoverSessionToken() }
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused == false)

        away.withLock { $0 = false }
        if credential == nil { _ = try await client.discoverSessionToken() }
        _ = try await client.recentSessions(profile: nil)
        #expect(await client.credential == .sessionToken("second"))
    }

    // MARK: Check Again

    /// Check Again asks the backend, though Bot Mode stopped: a sign-in fixed there passes.
    @Test func checkAgainAsksTheBackendWhileBotModeIsStopped() async throws {
        let accepts = Mutex(false)
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in
            accepts.withLock { $0 } ? Self.sessions : Self.unauthorized
        })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"), localTokenProvider: nil)
        let signIn = try #require(ConnectionCheck.Environment.backend(client, signsIn: true).signIn)
        _ = try? await client.recentSessions(profile: nil)
        await client.refuse()

        #expect(await signIn(.init(place: .backend, signIn: .token))?.id == "bot.refused")
        #expect(server.requests.count == 2, "The check reached the backend")
        #expect(await client.isRefused, "Still refused, the stop holds")
        _ = try? await client.recentSessions(profile: nil)
        #expect(server.requests.count == 2)

        accepts.withLock { $0 = true }
        #expect(await signIn(.init(place: .backend, signIn: .token)) == nil)
        #expect(await client.isRefused == false)
    }

    /// A check the network cut off learned nothing: the stop holds as it was.
    @Test func aCheckTheNetworkCutOffKeepsTheStop() async throws {
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in .page(500, "text/plain", Data("No".utf8)) })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"), localTokenProvider: nil)
        await client.refuse()

        await #expect(throws: BackendClient.Failure.http(500, nil)) { try await client.checkSignIn() }
        #expect(await client.isRefused)
    }

    /// An Automatic sign-in with nothing saved is checked by reading the token, as connecting
    /// does, so a withheld one says so rather than "refused".
    @Test func checkAgainNamesAWithheldToken() async throws {
        let server = try await LoopbackServer.start(answeringHeads: { line, _, _ in
            line.contains("/api/status") ? Self.status : line.hasPrefix("GET / ") ? Self.page(token: nil) : Self.unauthorized
        })
        defer { server.stop() }
        for credential in [nil, .sessionToken("old")] as [BackendCredential?] {
            let client = BackendClient(baseURL: server.baseURL, credential: credential, rereadsSessionToken: true, localTokenProvider: nil)
            await client.refuse()
            let signIn = try #require(ConnectionCheck.Environment.backend(client, signsIn: true).signIn)
            #expect(await signIn(.init(place: .backend, signIn: .automatic))?.id == "bot.tokenWithheld")
            #expect(await client.isRefused)
        }
    }

    /// With no sign-in saved the backend is never asked, so Check Again doesn't say it refused one.
    @Test(arguments: [BackendLink.SignIn.password, .token])
    func checkAgainWithNoSavedSignInStillSaysSo(method: BackendLink.SignIn) async throws {
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in Self.unauthorized })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: nil, localTokenProvider: nil)
        let signIn = try #require(ConnectionCheck.Environment.backend(client, signsIn: true).signIn)

        let found = await signIn(.init(place: .backend, name: "Studio", signIn: method))
        #expect(found?.id == "bot.signInMissing")
        #expect(found?.headline == "Sign in to Bot Mode on Studio")
        #expect(server.requests.isEmpty)
    }

    /// A sign-in the Keychain can be read for by now passes, for the reconnect to use; a Keychain
    /// that still can't be read says that, not that nothing is saved.
    @Test func checkAgainReadsTheKeychainAgain() async throws {
        let client = BackendClient(baseURL: URL(string: "http://127.0.0.1:1")!, credential: nil, localTokenProvider: nil)
        let context = Problem.Context(place: .backend, signIn: .token)

        let found = try #require(ConnectionCheck.Environment.backend(client, signsIn: true, saved: { .sessionToken("saved") }).signIn)
        #expect(await found(context) == nil)

        let locked = try #require(ConnectionCheck.Environment.backend(client, signsIn: true, saved: {
            throw HermesError.keychainUnavailable(status: errSecInteractionNotAllowed)
        }).signIn)
        let problem = await locked(context)
        #expect(problem == Problem.of(HermesError.keychainUnavailable(status: errSecInteractionNotAllowed), in: context))
        #expect(problem?.id != "bot.signInMissing")
    }

    // MARK: The backend

    private static func call(_ client: BackendClient, socket: Bool) async throws {
        if socket {
            try await client.connectGatewaySocket().close()
        } else {
            _ = try await client.recentSessions(profile: nil)
        }
    }

    private static let sessions = LoopbackServer.Answer.json(200, headers: [], #"{"sessions":[]}"#)
    private static let unauthorized = LoopbackServer.Answer.json(401, headers: [], #"{"detail":"Unauthorized"}"#)
    private static let status = LoopbackServer.Answer.json(200, headers: [], #"{"version":"1.0.0","auth_required":false}"#)
    private static let refusedSocket = LoopbackServer.Answer.webSocketFrames([.close(4401)])
    /// `gateway.ready`, then the answer to `client.capabilities`.
    private static let openSocket = LoopbackServer.Answer.webSocketFrames([
        .text(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{}}}"#),
        .wait(0.2),
        .text(#"{"jsonrpc":"2.0","id":"r1","result":{}}"#),
    ])

    private static func page(token: String?) -> LoopbackServer.Answer {
        let script = token.map { "<script>window.__HERMES_SESSION_TOKEN__=\"\($0)\";</script>" } ?? ""
        return .page(200, "text/html", Data("<html><head>\(script)</head></html>".utf8))
    }
}
