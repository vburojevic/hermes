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
        /// Optional scripted sequence of tokens for `GET /` (pops from front before falling back to
        /// `pageToken`).
        var pageTokenQueue: [String?] = []
        /// HTTP status for `GET /` (default 200; 404 simulates `serves_spa=False`).
        var pageStatus = 200
        /// Optional scripted sequence of HTTP statuses for `GET /` (pops from front before falling
        /// back to `pageStatus`).
        var pageStatusQueue: [Int] = []
        /// Delay (seconds) before answering `GET /`, to hold a token refresh in flight deterministically.
        var pageDelay: TimeInterval = 0
        /// Delay (seconds) before answering a rejected `/api/ws`, to overlap a socket 403 with an
        /// in-flight REST refresh deterministically.
        var wsRejectDelay: TimeInterval = 0
        /// Reject unauthorized `/api/ws` with HTTP `wsRejectStatus` (default 403) before 101 Switching
        /// Protocols, matching Hermes Agent 1.0+'s pre-accept `ws.close(code=4401)`.
        var rejectWSPreAccept = false
        var wsRejectStatus = 403
        /// Return a fixed non-auth HTTP status (e.g. 502) on `/api/ws` and optionally `/api/sessions`.
        var wsHTTPStatus: Int? = nil
        var restHTTPStatus: Int? = nil
        /// Mint a WS ticket on `POST /api/auth/ws-ticket` even if `/api/sessions` refuses cookies.
        var mintWSTicket = false
        /// Whether `GET /api/status` reports `auth_required: true`.
        var authRequired = false
        /// Include a `profiles.list` (`r2`) reply frame on opened sockets, for `BackendClient.probe`.
        var serveProbeProfiles = false
    }

    @Test func oneRefusalAfterTheTokenChangedReadsItAgainAndRetries() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let saved = Mutex<[BackendCredential]>([])
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("old"),
            rereadsSessionToken: true,
            onCredentialChange: { credential in
                saved.withLock { $0.append(credential) }
            },
            localTokenProvider: nil
        )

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/status"])

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(Self.paths(server).count == 3)
    }

    @Test func concurrentRefusalsShareOnePageRead() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: credential, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: automatic, localTokenProvider: nil)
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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("old"), rereadsSessionToken: true, localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("same"), rereadsSessionToken: true, localTokenProvider: nil)

        try await client.connectGatewaySocket().close()
        try await client.connectGatewaySocket().close()

        #expect(await client.isRefused == false)
        #expect(Self.paths(server) == ["/api/ws", "/api/ws", "/", "/api/ws"])
    }

    /// A refusal of a request stops the socket too, so the roster's reconnects send nothing.
    @Test func aRequestRefusalAlsoStopsTheSocket() async throws {
        let server = try await Self.backend(Backend(pageToken: "new", acceptedToken: "new"))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"), localTokenProvider: nil)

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
        let client = BackendClient(baseURL: server.baseURL, credential: .sessionToken("pasted"), localTokenProvider: nil)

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
        let server = try await LoopbackServer.start(answeringHeads: { line, _, _ in
            line.contains("/api/status")
                ? .page(200, "application/json", Data(#"{"version":"1.0.0","auth_required":false}"#.utf8))
                : .page(status, "application/json", Data(#"{"detail":"The web UI isn't built."}"#.utf8))
        })
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: nil, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.discoverSessionToken()
        }
    }

    @Test func aStartPageWithoutATokenHasNone() async throws {
        let server = try await Self.backend(Backend(pageToken: nil, acceptedToken: nil))
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: nil, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.discoverSessionToken()
        }
    }

    // MARK: Hermes 1.0+ loopback rendezvous & pre-accept WS auth rejection

    /// Hermes 1.0+ sets `html_token=False` and rejects bad `/api/ws` tokens before `ws.accept()`
    /// (HTTP 403 -> `URLError.badServerResponse`). On loopback, an Automatic link recovers from a
    /// restart's rotated token via `localTokenProvider`, saves it, and opens the socket.
    @Test(arguments: [200, 404])
    func automaticLinkRecoversFromPreAcceptWS403ViaLocalTokenProvider(pageStatus: Int) async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "fresh-1", pageStatus: pageStatus, rejectWSPreAccept: true)
        )
        defer { server.stop() }
        let saved = Mutex<[BackendCredential]>([])
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            onCredentialChange: { credential in
                saved.withLock { $0.append(credential) }
            },
            localTokenProvider: { _ in "fresh-1" }
        )

        let socket = try await client.connectGatewaySocket()
        await socket.close()

        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("fresh-1"))
        #expect(saved.withLock { $0 } == [.sessionToken("fresh-1")])
        #expect(Self.paths(server) == ["/api/ws", "/", "/api/ws"])
        #expect(Self.socketToken(in: server.requests.last ?? "") == "fresh-1")
    }

    /// A REST 401 on an Automatic link when HTML withholds the token (200 without token or 404)
    /// also recovers via `localTokenProvider` and retries the request once.
    @Test(arguments: [200, 404])
    func automaticLinkRecoversFromREST401ViaLocalTokenProvider(pageStatus: Int) async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "fresh-rest", pageStatus: pageStatus)
        )
        defer { server.stop() }
        let saved = Mutex<[BackendCredential]>([])
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            onCredentialChange: { credential in
                saved.withLock { $0.append(credential) }
            },
            localTokenProvider: { _ in "fresh-rest" }
        )

        _ = try await client.recentSessions(profile: nil)

        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("fresh-rest"))
        #expect(saved.withLock { $0 } == [.sessionToken("fresh-rest")])
        #expect(Self.paths(server) == ["/api/sessions", "/", "/api/sessions"])
        #expect(Self.token(in: server.heads.last ?? "") == "fresh-rest")
    }

    /// Without a local rendezvous token, an Automatic link hitting pre-accept WS 403 propagates
    /// `Failure.tokenNotFound` (never `URLError.badServerResponse` and never generic
    /// `signInRequired`) and latches the stop so no reconnect spin happens.
    @Test func automaticLinkWithoutLocalTokenPropagatesTokenNotFoundOnPreAcceptWS403() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "rotated", rejectWSPreAccept: true)
        )
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            localTokenProvider: nil
        )

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == ["/api/ws", "/", "/api/status"])

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(Self.paths(server) == ["/api/ws", "/", "/api/status"], "No further requests once stopped")
    }

    /// When a re-read finds a token that the backend still rejects pre-accept, the REST probe
    /// confirms 401, latches refusal, and throws `Failure.signInRequired` cleanly.
    @Test func automaticLinkStillRejectedAfterLocalTokenLatchesRefusalViaRESTProbe() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: nil, rejectWSPreAccept: true)
        )
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            localTokenProvider: { _ in "also-rejected" }
        )

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(await client.isRefused)
        #expect(Self.paths(server) == ["/api/ws", "/", "/api/ws", "/api/sessions"])

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(Self.paths(server).count == 4, "No further requests once refused")
    }

    /// If `receiveLoop()` hits an early pre-accept upgrade rejection and calls `shutdown(error:)`
    /// before `connect()`'s task group enters `waitForReady()`, `waitForReady()` must rethrow the
    /// recorded failure immediately instead of hanging until `readyTimeout`.
    @Test func earlySocketShutdownBeforeWaitForReadyThrowsRecordedErrorImmediately() async throws {
        let socket = GatewaySocket(url: URL(string: "ws://127.0.0.1:1/api/ws")!)
        await socket.shutdown(error: URLError(.badServerResponse))

        let thrown = await #expect(throws: URLError.self) {
            try await socket.waitForReady()
        }
        #expect(thrown?.code == .badServerResponse)
    }

    /// Concurrent pre-accept WS 403 refusals under cooperative-pool contention must all fail fast
    /// with `Failure.signInRequired` and latch refusal without timing out on the first `/api/ws`.
    @Test func concurrentPreAcceptWS403RefusalsFailFastAndLatch() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: nil, rejectWSPreAccept: true)
        )
        defer { server.stop() }

        let refusedCount = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<12 {
                group.addTask {
                    let client = BackendClient(
                        baseURL: server.baseURL,
                        credential: .sessionToken("stale"),
                        rereadsSessionToken: true,
                        localTokenProvider: { _ in "also-rejected" }
                    )
                    let ok: Bool
                    do {
                        _ = try await client.connectGatewaySocket()
                        ok = false
                    } catch {
                        let isRefused = await client.isRefused
                        ok = error as? BackendClient.Failure == .signInRequired && isRefused
                    }
                    return ok
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(refusedCount == 12)
    }

    /// Token and password links encountering pre-accept WS 403 probe REST, observe 401, latch
    /// refusal, and throw `Failure.signInRequired` instead of looping `URLError.badServerResponse`.
    @Test(arguments: [
        BackendCredential.sessionToken("stale-pasted"),
        BackendCredential.cookies(["hermes_session_at": "stale-cookie"]),
    ])
    func tokenAndPasswordLinksClassifyPreAcceptWS403AsSignInRequired(credential: BackendCredential) async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "other", rejectWSPreAccept: true, mintWSTicket: true)
        )
        defer { server.stop() }
        let client = BackendClient(baseURL: server.baseURL, credential: credential, localTokenProvider: nil)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(await client.isRefused)
        let expectedFirstRound = credential == .sessionToken("stale-pasted")
            ? ["/api/ws", "/api/sessions"]
            : ["/api/auth/ws-ticket", "/api/ws", "/api/sessions"]
        #expect(Self.paths(server) == expectedFirstRound)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.connectGatewaySocket()
        }
        #expect(Self.paths(server) == expectedFirstRound, "Refused link sends nothing more")
    }

    /// A non-auth upgrade failure (such as a proxy 502) does not latch refusal and preserves
    /// `URLError.badServerResponse` so `BotRoster` keeps its normal reconnect backoff.
    @Test(arguments: [false, true])
    func proxy502OnWSUpgradePreservesBadServerResponse(automatic: Bool) async throws {
        let server = try await Self.backend(
            Backend(pageToken: "tok", acceptedToken: "tok", wsHTTPStatus: 502, restHTTPStatus: 502)
        )
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("tok"),
            rereadsSessionToken: automatic,
            localTokenProvider: nil
        )

        var caughtCode: URLError.Code?
        do {
            _ = try await client.connectGatewaySocket()
        } catch let error as URLError {
            caughtCode = error.code
        }
        #expect(caughtCode == .badServerResponse)
        #expect(await client.isRefused == false)
    }

    /// Overlapping stale REST 401 and pre-accept WS 403 while `GET /` is held back: the socket
    /// starts `/api/ws` before `isRefused` is set, REST 401 provisionally latches `isRefused` and
    /// holds `GET /` open, and the socket's 403 arrives mid-refresh. The socket joins the in-flight
    /// Automatic refresh instead of interpreting the provisional latch as a permanent refusal.
    @Test(arguments: ["fresh-overlap" as String?, nil])
    func overlappingREST401AndPreAcceptWS403JoinsInflightRefresh(rotatedToken: String?) async throws {
        let server = try await Self.backend(
            Backend(
                pageToken: rotatedToken,
                acceptedToken: rotatedToken ?? "server-only",
                pageDelay: 0.6,
                wsRejectDelay: 0.25,
                rejectWSPreAccept: true
            )
        )
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            localTokenProvider: nil
        )

        // Start `/api/ws` first so it passes the initial `isRefused` check and waits for its delayed 403.
        let wsTask = Task { try await client.connectGatewaySocket() }
        while !Self.paths(server).contains("/api/ws") {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Now REST 401 arrives immediately, sets provisional `isRefused = true`, and starts delayed `GET /`.
        let restTask = Task { try await client.recentSessions(profile: nil) }
        while !Self.paths(server).contains("/") {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await client.isRefused)

        if let rotatedToken {
            _ = try await restTask.value
            let socket = try await wsTask.value
            await socket.close()
            #expect(await client.isRefused == false)
            #expect(await client.credential == .sessionToken(rotatedToken))
            #expect(Self.paths(server).filter { $0 == "/api/ws" }.count == 2)
        } else {
            await #expect(throws: BackendClient.Failure.tokenNotFound) {
                _ = try await restTask.value
            }
            await #expect(throws: BackendClient.Failure.tokenNotFound) {
                _ = try await wsTask.value
            }
            #expect(await client.isRefused)
            #expect(Self.paths(server).filter { $0 == "/api/ws" }.count == 1)
        }
        #expect(Self.paths(server).filter { $0 == "/" }.count == 1, "Both callers share one page read")
    }

    /// A transient discovery failure during an Automatic re-read (REST 401 or post-upgrade WS 4401)
    /// releases the provisional latch and throws the transient error, so a later healthy restart
    /// recovers automatically without `allowRequests()`.
    @Test(arguments: [false, true])
    func transientDiscoveryFailureRecoversOnHealthyRestartWithoutAllowRequests(viaSocket: Bool) async throws {
        let server = try await Self.backend(
            Backend(pageToken: "recovered-token", acceptedToken: "recovered-token", pageStatusQueue: [500])
        )
        defer { server.stop() }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            localTokenProvider: nil
        )

        await #expect(throws: BackendClient.Failure.http(500, "Not Found")) {
            if viaSocket {
                _ = try await client.connectGatewaySocket()
            } else {
                _ = try await client.recentSessions(profile: nil)
            }
        }
        #expect(await client.isRefused == false, "Transient page error must not latch a permanent refusal")

        // Next attempt recovers cleanly without `allowRequests()`.
        if viaSocket {
            let socket = try await client.connectGatewaySocket()
            await socket.close()
        } else {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("recovered-token"))
    }

    /// A delayed local loopback refresh that finishes after switching the same Bot to a different
    /// destination must never overwrite the new destination's credential.
    @Test(arguments: [false, true])
    func delayedLocalRefreshAfterDestinationSwitchLeavesNewCredentialIntact(invalidateOldClient: Bool) async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "local-loopback-secret", pageDelay: 0.4)
        )
        defer { server.stop() }

        let persisted = Mutex<BackendCredential?>(.sessionToken("stale-local"))
        let gate = BackendCredentialGate(url: server.baseURL)
        let oldGeneration = gate.currentGeneration
        let oldURL = server.baseURL
        let oldClient = BackendClient(
            baseURL: oldURL,
            credential: .sessionToken("stale-local"),
            rereadsSessionToken: true,
            onCredentialChange: { newCredential in
                _ = gate.persistIfCurrent(generation: oldGeneration, expectedURL: oldURL) {
                    persisted.withLock { $0 = newCredential }
                }
            },
            localTokenProvider: { _ in "local-loopback-secret" }
        )

        let refreshTask = Task { try? await oldClient.recentSessions(profile: nil) }
        while !Self.paths(server).contains("/") {
            try await Task.sleep(for: .milliseconds(10))
        }

        // Switch the same Bot to a remote backend and store its credential while `GET /` is in flight.
        let remoteURL = URL(string: "https://remote.example.com:9119")!
        let remoteCredential = BackendCredential.sessionToken("remote-secret")
        gate.activate(url: remoteURL) {
            persisted.withLock { $0 = remoteCredential }
        }
        if invalidateOldClient {
            await oldClient.invalidate()
        }

        _ = await refreshTask.value
        // Give the delayed `GET /` and any in-flight callback time to settle.
        try await Task.sleep(for: .milliseconds(500))
        #expect(persisted.withLock { $0 } == remoteCredential)
    }

    /// Calling `refuse()` while an Automatic refresh's `GET /` is still in flight must keep the
    /// explicit stop intact: no retry, no credential mutation or persistence, and subsequent calls
    /// stay blocked until `allowRequests()`.
    @Test(arguments: [false, true])
    func explicitRefuseDuringDelayedAutomaticRefreshBlocksRetryAndWrite(htmlProvidesToken: Bool) async throws {
        let server = try await Self.backend(
            Backend(
                pageToken: htmlProvidesToken ? "rotated" : nil,
                acceptedToken: "rotated",
                pageDelay: 0.35
            )
        )
        defer { server.stop() }

        let writes = Mutex<[BackendCredential]>([])
        let localProvider: (@Sendable (URL) -> String?)?
        if htmlProvidesToken {
            localProvider = nil
        } else {
            localProvider = { _ in "rotated" }
        }
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: .sessionToken("stale"),
            rereadsSessionToken: true,
            onCredentialChange: { credential in writes.withLock { $0.append(credential) } },
            localTokenProvider: localProvider
        )

        let callTask = Task {
            await #expect(throws: BackendClient.Failure.signInRequired) {
                _ = try await client.recentSessions(profile: nil)
            }
        }
        while !Self.paths(server).contains("/") {
            try await Task.sleep(for: .milliseconds(10))
        }

        await client.refuse()
        _ = await callTask.value

        // Wait past the delayed start page response to confirm nothing retries or writes late.
        try await Task.sleep(for: .milliseconds(450))
        #expect(writes.withLock { $0 }.isEmpty)
        #expect(await client.credential == .sessionToken("stale"))
        #expect(await client.isRefused == true)
        #expect(Self.paths(server).filter { $0 == "/api/sessions" }.count == 1)

        // Subsequent signed-in requests stay stopped without hitting the backend.
        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await client.recentSessions(profile: nil)
        }
        #expect(Self.paths(server).filter { $0 == "/api/sessions" }.count == 1)
        #expect(writes.withLock { $0 }.isEmpty)

        // Lifting the stop via Check Again lets the next call refresh and succeed.
        await client.allowRequests()
        _ = try await client.recentSessions(profile: nil)
        #expect(await client.isRefused == false)
        #expect(await client.credential == .sessionToken("rotated"))
        #expect(writes.withLock { $0 } == [.sessionToken("rotated")])
    }

    /// Even when a direct `discoverSessionToken()` finishes its delayed `GET /` after `refuse()`,
    /// it rejects the superseded discovery without calling `localTokenProvider`, applying the token,
    /// or clearing the explicit stop.
    @Test func explicitRefuseDuringDelayedDiscoverSessionTokenDoesNotApplyOrWrite() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "rotated-local", pageDelay: 0.25)
        )
        defer { server.stop() }

        let writes = Mutex<[BackendCredential]>([])
        let localReads = Mutex(0)
        let client = BackendClient(
            baseURL: server.baseURL,
            credential: nil,
            rereadsSessionToken: true,
            onCredentialChange: { credential in writes.withLock { $0.append(credential) } },
            localTokenProvider: { _ in
                localReads.withLock { $0 += 1 }
                return "rotated-local"
            }
        )

        let discoverTask = Task {
            await #expect(throws: BackendClient.Failure.signInRequired) {
                _ = try await client.discoverSessionToken()
            }
        }
        while !Self.paths(server).contains("/") {
            try await Task.sleep(for: .milliseconds(10))
        }

        await client.refuse()
        _ = await discoverTask.value

        #expect(localReads.withLock { $0 } == 0)
        #expect(writes.withLock { $0 }.isEmpty)
        #expect(await client.credential == nil)
        #expect(await client.isRefused == true)

        await client.allowRequests()
        let token = try await client.discoverSessionToken()
        #expect(token == "rotated-local")
        #expect(await client.isRefused == false)
        #expect(writes.withLock { $0 } == [.sessionToken("rotated-local")])
    }

    // MARK: Edit Gateway Bot Mode probe

    /// Edit Gateway testing a pasted or saved session token classifies pre-accept WebSocket auth
    /// rejections (HTTP 403 / 401 -> `URLError.badServerResponse`, confirmed via REST 401) as
    /// `Failure.signInRequired` without reading `GET /` or falling back to a local token.
    @Test(arguments: [
        (403, "stale-pasted", nil as BackendCredential?),
        (403, "", BackendCredential.sessionToken("stale-saved")),
        (401, "stale-pasted", nil as BackendCredential?),
    ])
    func probeTokenClassifiesPreAcceptWSRejectionAsSignInRequired(
        wsRejectStatus: Int, token: String, existing: BackendCredential?
    ) async throws {
        let server = try await Self.backend(
            Backend(pageToken: "other", acceptedToken: "other", rejectWSPreAccept: true, wsRejectStatus: wsRejectStatus)
        )
        defer { server.stop() }
        let localReads = Mutex(0)

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .token,
                token: token,
                username: "",
                password: "",
                existing: existing,
                localTokenProvider: { _ in
                    localReads.withLock { $0 += 1 }
                    return "other"
                }
            )
        }
        #expect(localReads.withLock { $0 } == 0)
        #expect(Self.paths(server) == ["/api/status", "/api/ws", "/api/sessions"])
    }

    /// Edit Gateway testing a session token against a backend that closes `/api/ws` with 4401
    /// classifies the refusal as `Failure.signInRequired`, matching live `BotRoster` connections.
    @Test func probeTokenClassifiesClose4401AsSignInRequired() async throws {
        let server = try await Self.backend(Backend(pageToken: nil, acceptedToken: "other"))
        defer { server.stop() }

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .token,
                token: "wrong",
                username: "",
                password: "",
                existing: nil,
                localTokenProvider: nil
            )
        }
        #expect(Self.paths(server) == ["/api/status", "/api/ws"])
    }

    /// A non-auth upgrade failure (such as a proxy 502 on `/api/ws` and `/api/sessions`) stays
    /// `URLError.badServerResponse` during Edit Gateway probe instead of misreporting sign-in refused.
    @Test func probeTokenPreservesBadServerResponseOnProxy502() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: "tok", wsHTTPStatus: 502, restHTTPStatus: 502)
        )
        defer { server.stop() }

        var caughtCode: URLError.Code?
        do {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .token,
                token: "tok",
                username: "",
                password: "",
                existing: nil,
                localTokenProvider: nil
            )
        } catch let error as URLError {
            caughtCode = error.code
        }
        #expect(caughtCode == .badServerResponse)
        #expect(Self.paths(server) == ["/api/status", "/api/ws", "/api/sessions"])
    }

    /// Edit Gateway testing a password link with stale saved cookies classifies pre-accept WS 403
    /// as `Failure.signInRequired` via the REST 401 probe.
    @Test func probePasswordStaleCookiesClassifyPreAcceptWS403AsSignInRequired() async throws {
        let server = try await Self.backend(
            Backend(
                pageToken: nil,
                acceptedToken: "other",
                rejectWSPreAccept: true,
                mintWSTicket: true,
                authRequired: true
            )
        )
        defer { server.stop() }

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .password,
                token: "",
                username: "admin",
                password: "",
                existing: .cookies(["hermes_session_at": "stale-cookie"]),
                localTokenProvider: nil
            )
        }
        #expect(Self.paths(server) == ["/api/status", "/api/auth/ws-ticket", "/api/ws", "/api/sessions"])
    }

    /// Edit Gateway testing an Automatic link recovers via the shared `connectGatewaySocket` re-read
    /// when a session token rotates between initial discovery and `/api/ws` pre-accept 403.
    @Test func probeAutomaticRecoversRotatedTokenOnPreAcceptWS403() async throws {
        let server = try await Self.backend(
            Backend(
                pageToken: nil,
                acceptedToken: "fresh-2",
                rejectWSPreAccept: true,
                serveProbeProfiles: true
            )
        )
        defer { server.stop() }
        let reads = Mutex(0)

        let probe = try await BackendClient.probe(
            url: server.baseURL,
            signIn: .automatic,
            token: "",
            username: "",
            password: "",
            existing: nil,
            localTokenProvider: { _ in
                let index = reads.withLock { count -> Int in
                    count += 1
                    return count
                }
                return index == 1 ? "stale-1" : "fresh-2"
            }
        )

        #expect(probe == BackendClient.Probe(credential: .sessionToken("fresh-2"), version: "1.0.0", botCount: 2))
        #expect(Self.paths(server) == ["/api/status", "/", "/api/ws", "/", "/api/ws"])
        #expect(Self.socketToken(in: server.requests.last ?? "") == "fresh-2")
    }

    /// Edit Gateway testing an Automatic link propagates `Failure.tokenNotFound` when pre-accept
    /// WS 403 triggers a re-read and the backend now withholds its session token.
    @Test func probeAutomaticPropagatesTokenNotFoundWhenWithheldOnReread() async throws {
        let server = try await Self.backend(
            Backend(
                pageToken: nil,
                acceptedToken: "rotated",
                pageTokenQueue: ["stale", nil],
                rejectWSPreAccept: true
            )
        )
        defer { server.stop() }

        await #expect(throws: BackendClient.Failure.tokenNotFound) {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .automatic,
                token: "",
                username: "",
                password: "",
                existing: nil,
                localTokenProvider: nil
            )
        }
        #expect(Self.paths(server) == ["/api/status", "/", "/api/ws", "/", "/api/status"])
    }

    /// Edit Gateway testing an Automatic link whose re-read token is still rejected pre-accept
    /// confirms 401 over REST and throws `Failure.signInRequired`.
    @Test func probeAutomaticClassifiesStillRejectedPreAcceptWS403AsSignInRequired() async throws {
        let server = try await Self.backend(
            Backend(pageToken: nil, acceptedToken: nil, rejectWSPreAccept: true)
        )
        defer { server.stop() }

        await #expect(throws: BackendClient.Failure.signInRequired) {
            _ = try await BackendClient.probe(
                url: server.baseURL,
                signIn: .automatic,
                token: "",
                username: "",
                password: "",
                existing: nil,
                localTokenProvider: { _ in "still-rejected" }
            )
        }
        #expect(Self.paths(server) == ["/api/status", "/", "/api/ws", "/", "/api/ws", "/api/sessions"])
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
            if path == "/api/status" {
                let authRequired = state.withLock { $0.authRequired }
                let providers = authRequired ? #"["basic"]"# : "[]"
                let json = #"{"version":"1.0.0","auth_required":\#(authRequired),"auth_providers":\#(providers)}"#
                return .page(200, "application/json", Data(json.utf8))
            }
            if path == "/" {
                let (status, token, delay) = state.withLock { backend -> (Int, String?, TimeInterval) in
                    let nextStatus = backend.pageStatusQueue.isEmpty ? backend.pageStatus : backend.pageStatusQueue.removeFirst()
                    let nextToken = backend.pageTokenQueue.isEmpty ? backend.pageToken : backend.pageTokenQueue.removeFirst()
                    return (nextStatus, nextToken, backend.pageDelay)
                }
                let answer: LoopbackServer.Answer
                if status != 200 {
                    answer = .page(status, "application/json", Data(#"{"detail":"Not Found"}"#.utf8))
                } else {
                    let script = token.map { "<script>window.__HERMES_SESSION_TOKEN__=\"\($0)\";</script>" } ?? ""
                    answer = .page(200, "text/html", Data("<html><head>\(script)</head></html>".utf8))
                }
                return delay > 0 ? .later(delay, answer) : answer
            }
            if path == "/api/auth/ws-ticket", state.withLock({ $0.mintWSTicket }) {
                return .page(200, "application/json", Data(#"{"ticket":"mock-ticket"}"#.utf8))
            }
            let call = calls.withLock { count in
                count += 1
                return count
            }
            let (accepted, rejectPreAccept, wsRejectStatus, wsRejectDelay, wsStatus, restStatus, serveProbeProfiles) = state.withLock {
                backend -> (Bool, Bool, Int, TimeInterval, Int?, Int?, Bool) in
                if refusing.contains(call) {
                    return (false, backend.rejectWSPreAccept, backend.wsRejectStatus, backend.wsRejectDelay, backend.wsHTTPStatus, backend.restHTTPStatus, backend.serveProbeProfiles)
                }
                if backend.refusals > 0 {
                    backend.refusals -= 1
                    return (false, backend.rejectWSPreAccept, backend.wsRejectStatus, backend.wsRejectDelay, backend.wsHTTPStatus, backend.restHTTPStatus, backend.serveProbeProfiles)
                }
                let token = path == "/api/ws" ? Self.socketToken(in: line) : Self.token(in: head)
                let ok = backend.acceptedToken != nil && token == backend.acceptedToken
                return (ok, backend.rejectWSPreAccept, backend.wsRejectStatus, backend.wsRejectDelay, backend.wsHTTPStatus, backend.restHTTPStatus, backend.serveProbeProfiles)
            }
            if path == "/api/ws" {
                if let wsStatus {
                    return .page(wsStatus, "text/plain", Data("Bad Gateway".utf8))
                }
                if !accepted, rejectPreAccept {
                    let body = wsRejectStatus == 401 ? #"{"detail":"Unauthorized"}"# : #"{"detail":"Forbidden"}"#
                    let answer: LoopbackServer.Answer = .page(wsRejectStatus, "application/json", Data(body.utf8))
                    return wsRejectDelay > 0 ? .later(wsRejectDelay, answer) : answer
                }
                let frames = serveProbeProfiles ? Self.openProbeSocket : Self.openSocket
                return accepted ? .webSocketFrames(frames) : .webSocketFrames([.close(4401)])
            }
            let answer: LoopbackServer.Answer
            if let restStatus {
                answer = .page(restStatus, "text/plain", Data("Bad Gateway".utf8))
            } else {
                answer = accepted ? .page(200, "application/json", Data(#"{"sessions":[]}"#.utf8))
                    : .page(401, "application/json", Data(#"{"detail":"Unauthorized"}"#.utf8))
            }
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

    /// `gateway.ready`, `client.capabilities` (`r1`), and `profiles.list` (`r2`) for `BackendClient.probe`.
    private static let openProbeSocket: [LoopbackServer.Frame] = [
        .text(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{}}}"#),
        .wait(0.1),
        .text(#"{"jsonrpc":"2.0","id":"r1","result":{}}"#),
        .wait(0.1),
        .text(#"{"jsonrpc":"2.0","id":"r2","result":{"profiles":[{"name":"default"},{"name":"ops"}]}}"#),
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
