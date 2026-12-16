import Foundation
import Synchronization
import Testing
@testable import HermesKit

/// An Automatic link reads the backend's session token from its start page. A signed-in call that
/// comes back 401 reads the page once more and is asked again once before Bot Mode counts the
/// sign-in as refused; a sign-in the backend still refuses stops after two requests and one page
/// read (`docs/setup.md` §4.1). These run a real loopback server: `BackendClient` builds its own
/// URL session, so a URL protocol stub can't reach it.
@Suite("Backend sign-in re-read", .timeLimit(.minutes(1)))
struct BackendRefreshRetryTests {
    /// What the server is doing: the token its page carries, the one the API accepts, and how
    /// many signed-in calls it still refuses whatever they carry.
    struct Backend: Sendable {
        var pageToken: String?
        var acceptedToken: String?
        var refusals = 0
    }

    @Test func oneRefusalAfterTheTokenChangedReadsItAgainAndRetries() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let saved = Mutex<[BackendCredential]>([])
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true) { credential in
            saved.withLock { $0.append(credential) }
        }

        _ = try await client.recentSessions(profile: nil)

        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("new"))
        #expect(saved.withLock { $0 } == [.sessionToken("new")])
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions"])
        #expect(Self.token(in: server.heads.last ?? "") == "new")
    }

    @Test func aPassingRefusalWithTheSameTokenClearsTheStopAndRetries() async throws {
        let server = try await Self.backend(Backend(pageToken: "same", acceptedToken: "same", refusals: 1))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true)

        _ = try await client.recentSessions(profile: nil)

        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("same"))
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions"])

        _ = try await client.recentSessions(profile: nil)
        #expect(Self.paths(server).count == 4, "Later calls reach the backend again")
    }

    @Test func aSignInStillRefusedStopsAfterTwoRequestsAndOnePageRead() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions"])

        for _ in 0..<3 {
            await #expect(throws: BackendClient.Failure.signInRequired) {
                _ = try await client.recentSessions(profile: nil)
            }
        }
        #expect(Self.paths(server).count == 3, "A refused sign-in sends nothing more: \(Self.paths(server))")
    }

    @Test func aPageWithoutATokenKeepsTheStop() async throws {
        let server = try await Self.backend(Backend(pageToken: nil, acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == ["/api/sessions", "/"])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(Self.paths(server).count == 2)
    }

    @Test func concurrentRefusalsShareOnePageRead() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask { _ = try await client.recentSessions(profile: nil) }
            }
            try await group.waitForAll()
        }

        let paths = Self.paths(server)
        #expect(paths.filter { $0 == "/" }.count == 1, "Page reads: \(paths)")
        #expect(paths.filter { $0 == "/api/sessions" }.count <= 16, "Each call is asked at most twice: \(paths)")
        #expect(await client.isRefused == false)
    }

    @Test func concurrentCallsToARefusingBackendShareOnePageReadAndThenStop() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        let failures = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    // One return: a `do` that awaits and its `catch` each returning miscompile at
                    // -O (swiftlang/swift#92698, Scripts/check-awaited-result.py).
                    let refused: Bool
                    do {
                        _ = try await client.recentSessions(profile: nil)
                        refused = false
                    } catch {
                        refused = error as? BackendClient.Failure == .signInRequired
                    }
                    return refused
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }

        #expect(failures == 8)
        let paths = Self.paths(server)
        #expect(paths.filter { $0 == "/" }.count == 1, "Page reads: \(paths)")
        #expect(paths.filter { $0 == "/api/sessions" }.count <= 16, "Each call is asked at most twice: \(paths)")
        #expect(await client.isRefused)

        _ = try? await client.recentSessions(profile: nil)
        #expect(Self.paths(server).count == paths.count, "Nothing more after the stop")
    }

    /// A call that succeeds after a re-read lets the next passing 401 read the page again.
    @Test func aRefusalAfterASuccessReadsTheTokenAgain() async throws {
        let server = try await Self.backend(Backend(pageToken: "same", acceptedToken: "same"), refusing: [1, 3])
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true)

        _ = try await client.recentSessions(profile: nil)
        _ = try await client.recentSessions(profile: nil)

        #expect(await client.isRefused == false)
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions", "/api/sessions", "/", "/api/sessions"])
    }

    /// A call sent with the token just read, while the retry is still out, adds no page read:
    /// its 401 refuses that token too, whichever of the two answers lands first.
    @Test(arguments: [false, true])
    func aCallSentWhileTheRetryIsOutReadsNoPageAgain(answeredAfterTheRetry: Bool) async throws {
        let server = try await Self.backend(
            Backend(pageToken: "new", acceptedToken: nil),
            delays: [2: 0.4, 3: answeredAfterTheRetry ? 0.8 : 0]
        )
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        let first = Task { try await client.recentSessions(profile: nil) }
        // The retry reached the backend, so the page was read, and its 401 is still held back.
        while Self.paths(server).filter({ $0 == "/api/sessions" }).count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await first.value
        }

        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions", "/api/sessions"])
        #expect(await client.isRefused)
        _ = try? await client.recentSessions(profile: nil)
        #expect(Self.paths(server).count == 4, "Nothing more after the stop: \(Self.paths(server))")
    }

    /// Token and password links never read the page: a refusal stops at the first request, as
    /// before.
    @Test(arguments: [BackendCredential.sessionToken("pasted"), .cookies(["hermes_session": "signed-in"])])
    func tokenAndPasswordLinksStopAtTheFirstRefusal(credential: BackendCredential) async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: credential)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        #expect(await client.credential == credential)
        #expect(Self.paths(server) == ["/api/sessions"])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(Self.paths(server).count == 1)
    }

    /// Check Again lets one more round through, re-read included.
    @Test func checkAgainAllowsOneMoreRound() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        _ = try? await client.recentSessions(profile: nil)
        await client.allowRequests()
        _ = try? await client.recentSessions(profile: nil)

        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions", "/api/sessions", "/", "/api/sessions"])
        #expect(await client.isRefused)
    }

    // MARK: Bot Mode's socket

    /// The socket is held back by the same stop: a refused sign-in costs one socket on a token
    /// link, and two sockets and one page read on an Automatic one, then nothing reaches the
    /// backend, socket or request, until Check Again lets one more round through.
    @Test(arguments: [true, false])
    func aSocketRefusalStopsSocketsAndRequestsUntilCheckAgain(automatic: Bool) async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: automatic)
        let round = automatic ? ["/api/ws", "/", "/api/ws"] : ["/api/ws"]

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == round)

        for _ in 0..<3 {
            await #expect(throws: BackendClient.Failure.signInRequired) {
                _ = try await client.connectGatewaySocket()
            }
        }
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(Self.paths(server) == round, "A refused sign-in sends nothing more")

        await client.allowRequests()
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(Self.paths(server) == round + round)
        #expect(await client.isRefused)
    }

    /// `hermes serve` restarted with a new token: the socket reads the page once and opens with it.
    @Test func aRotatedTokenOpensTheSocket() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true)

        let socket = try await client.connectGatewaySocket()
        await socket.close()

        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("new"))
        #expect(Self.paths(server) == ["/api/ws", "/", "/api/ws"])
        #expect(Self.socketToken(in: server.requests.last ?? "") == "new")
    }

    /// A socket that opened vouches for the token it carried, so a later refusal, a restart that
    /// rotated it again, reads the page once more.
    @Test func aRefusalAfterASocketOpenedReadsTheTokenAgain() async throws {
        let server = try await Self.backend(Backend(pageToken: "same", acceptedToken: "same"), refusing: [2])
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true)

        try await client.connectGatewaySocket().close()
        try await client.connectGatewaySocket().close()

        #expect(await client.isRefused == false)
        #expect(Self.paths(server) == ["/api/ws", "/api/ws", "/", "/api/ws"])
    }

    /// A refusal of a request stops the socket too, so the roster's reconnects send nothing.
    @Test func aRequestRefusalAlsoStopsTheSocket() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"))

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(Self.paths(server) == ["/api/sessions"])
    }

    /// Saving a token lifts the stop, even the same one again: the person asked to try it.
    @Test(arguments: ["pasted", "new"])
    func savingATokenLiftsTheStop(token: String) async throws {
        let server = try await Self.backend(Backend(pageToken: nil, acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"))

        _ = try? await client.connectGatewaySocket()
        #expect(await client.isRefused)

        await client.useSessionToken(token)
        let socket = try? await client.connectGatewaySocket()
        await socket?.close()

        #expect(Self.paths(server) == ["/api/ws", "/api/ws"])
        #expect((socket != nil) == (token == "new"))
    }

    // MARK: Start page

    /// A gateway's Webapp has no token for the app: a page without one, its 404 while the page
    /// isn't built, and its 503 with a reason when `hermes update` couldn't build it all read as
    /// `tokenNotFound`, which stops Bot Mode with the token steps. A proxy's bare 503 doesn't.
    @Test(arguments: [404, 503])
    func aWebappWithoutItsPageHasNoToken(status: Int) async throws {
        let server = try await LoopbackServer.start(answeringHeads: { _, _, _ in
            .page(status, "application/json", Data(#"{"detail":"The web UI isn't built."}"#.utf8))
        })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: nil)

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.discoverSessionToken()
        }
    }

    @Test func aStartPageWithoutATokenHasNone() async throws {
        let server = try await Self.backend(Backend(pageToken: nil, acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: nil)

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.discoverSessionToken()
        }
    }

    // MARK: Helpers

    /// A backend that serves its start page with `pageToken` and answers `/api/sessions` with an
    /// empty page when the request carries `acceptedToken`, 401 otherwise. `/api/ws` takes the
    /// token in its query, says `gateway.ready` and answers `client.capabilities`, or closes with
    /// 4401 as Hermes does. `refusing` names signed-in calls, sockets included (counted from 1),
    /// refused whatever they carry, and `delays` holds the answer to the nth one back by that
    /// many seconds.
    private static func backend(
        _ start: Backend, refusing: Set<Int> = [], delays: [Int: TimeInterval] = [:]
    ) async throws -> LoopbackServer {
        let state = Mutex(start)
        let calls = Mutex(0)
        return try await LoopbackServer.start(answeringHeads: { line, head, _ in
            let path = Self.path(of: line)
            if path == "/" {
                let token = state.withLock { $0.pageToken }
                let script = token.map { "<script>window.__HERMES_SESSION_TOKEN__=\"\($0)\";</script>" } ?? ""
                return .page(200, "text/html", Data("<html><head>\(script)</head></html>".utf8))
            }
            let call = calls.withLock { count in
                count += 1
                return count
            }
            let accepted = !refusing.contains(call) && state.withLock { backend in
                if backend.refusals > 0 {
                    backend.refusals -= 1
                    return false
                }
                let token = path == "/api/ws" ? Self.socketToken(in: line) : Self.token(in: head)
                return backend.acceptedToken != nil && token == backend.acceptedToken
            }
            if path == "/api/ws" {
                return accepted ? .webSocketFrames(Self.openSocket) : .webSocketFrames([.close(4401)])
            }
            let answer: LoopbackServer.Answer = accepted ? .page(200, "application/json", Data(#"{"sessions":[]}"#.utf8))
                : .page(401, "application/json", Data(#"{"detail":"Unauthorized"}"#.utf8))
            guard let delay = delays[call], delay > 0 else { return answer }
            return .later(delay, answer)
        })
    }

    private static func path(of requestLine: String) -> String {
        let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        return target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
    }

    private static func paths(_ server: LoopbackServer) -> [String] {
        server.requests.map(path(of:))
    }

    /// `gateway.ready`, then the answer to the socket's first request, `client.capabilities`.
    private static let openSocket: [LoopbackServer.Frame] = [
        .text(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{}}}"#),
        .wait(0.2),
        .text(#"{"jsonrpc":"2.0","id":"r1","result":{}}"#),
    ]

    private static func socketToken(in requestLine: String) -> String? {
        let target = requestLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        return URLComponents(string: target)?.queryItems?.first { $0.name == "token" }?.value
    }

    private static func token(in head: String) -> String? {
        head.components(separatedBy: "\r\n")
            .first { $0.lowercased().hasPrefix("x-hermes-session-token:") }
            .map { $0.dropFirst("x-hermes-session-token:".count).trimmingCharacters(in: .whitespaces) }
    }
}
