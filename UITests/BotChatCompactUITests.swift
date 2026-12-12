import XCTest

/// Compact Chat in a Bot Chat on Hermes 1.0: `/compact` and `/new` compact the chat through
/// `session.mutate`, and a refusal shows the banner with Try Again (`docs/sessions-and-models.md`
/// §3, `docs/bots-groups-skills.md` §1), against the mock with Hermes 1.0's session calls:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642 --session-relay`.
/// Elsewhere: pass `HERMES_MOCK_GATEWAY=…` and `HERMES_MOCK_BACKEND=…` to xcodebuild. Each test
/// attaches its screens as `<device>-<what>`; on iPad they run in landscape.
final class BotChatCompactUITests: XCTestCase {
    private let mock = CompactMock()

    override func setUp() async throws {
        // Each screen is attached before its checks, so a failing run still records every screen.
        continueAfterFailure = true
        await MainActor.run {
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        }
    }

    override func tearDown() async throws {
        // A failed test leaves no lost race armed on the mock.
        _ = try? await mock.call("mock.mutate.conflict", ["count": 0])
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// `/compact` after a reply: Hermes's headline lands in the chat, from one `session.mutate`
    /// compress, never the retired `session.compress`.
    @MainActor
    func testCompactCompactsTheBotChat() async throws {
        let before = try await mock.compressCalls()
        let app = launch("-HERMES_SEND_FIRST", "Tell me about tide pools", "-HERMES_SEND", "/compact")
        let notice = element(in: app, contains: "Compressed:")
        _ = notice.waitForExistence(timeout: 90)
        try await Task.sleep(for: .seconds(1))
        attach("compact")
        XCTAssertTrue(notice.exists, "no compaction headline in the chat")
        XCTAssertFalse(element(in: app, beginsWith: "Couldn't compact").exists, "a failure banner after compacting")
        let after = try await mock.compressCalls()
        XCTAssertEqual(after, before + 1, "the app didn't compact through session.mutate")
    }

    /// `/new` compacts too, since a Bot Chat is one conversation, and says so before the headline.
    @MainActor
    func testNewCompactsAndSaysWhy() async throws {
        let app = launch("-HERMES_SEND_FIRST", "What lives in a tide pool?", "-HERMES_SEND", "/new")
        let notice = element(in: app, contains: "so this one was compacted instead. Compressed:")
        _ = notice.waitForExistence(timeout: 90)
        try await Task.sleep(for: .seconds(1))
        attach("new")
        XCTAssertTrue(notice.exists, "/new didn't say it compacted the chat instead")
    }

    /// Hermes refuses twice (the chat changed elsewhere, then again on the retry): the banner says
    /// it couldn't compact and why, and Try Again compacts once the chat is still.
    @MainActor
    func testARefusedCompactionOffersTryAgain() async throws {
        _ = try await mock.call("mock.mutate.conflict", ["count": 2])
        let refused = launch("-HERMES_SEND", "/compact")
        let banner = element(in: refused, beginsWith: "Couldn't compact this chat")
        _ = banner.waitForExistence(timeout: 60)
        try await Task.sleep(for: .seconds(1))
        attach("compact-refused")
        XCTAssertTrue(banner.exists, "no banner after Hermes refused")
        XCTAssertTrue(element(in: refused, contains: "changed on another device").exists, "the banner doesn't say why")
        // The banner's button opens the card, which has Try Again (`docs/errors.md` §2.1).
        let details = refused.buttons["Details"].firstMatch
        XCTAssertTrue(details.exists, "no Details on the banner")
        guard details.exists else { return }
        details.tap()
        let tryAgain = refused.buttons["Try Again"].firstMatch
        _ = tryAgain.waitForExistence(timeout: 10)
        attach("compact-refused-details")
        XCTAssertTrue(tryAgain.exists, "no Try Again")
        guard tryAgain.exists else { return }

        tryAgain.tap()
        let notice = element(in: refused, contains: "Compressed:")
        _ = notice.waitForExistence(timeout: 60)
        try await Task.sleep(for: .seconds(1))
        attach("compact-try-again")
        XCTAssertTrue(notice.exists, "Try Again didn't compact the chat")
    }

    // MARK: Helpers

    /// The Hermes Bot Chat, which `flags` then sends into.
    @MainActor
    private func launch(_ flags: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", mock.gateway.absoluteString, "-HERMES_BOOTSTRAP_KEY", mock.key,
            "-HERMES_BOOTSTRAP_BACKEND", mock.backend.absoluteString,
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2", "-welcome.checklist.hidden", "YES",
            "-HERMES_OPEN", "bot:default", "-HERMES_SEND_AFTER", "6",
        ] + flags
        app.launch()
        return app
    }

    @MainActor
    private func attach(_ name: String) {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(device)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func element(in app: XCUIApplication, beginsWith prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func element(in app: XCUIApplication, contains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}

/// The mock backend (`Tools/mock-hermes`) and its JSON-RPC socket, for its mock-only switches.
private struct CompactMock: Sendable {
    let gateway: URL
    let backend: URL
    let key = "dev-key-0123456789abcdef"

    init() {
        let bundle = Bundle(for: BotChatCompactUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        gateway = URL(string: setting("HermesMockGateway", "http://127.0.0.1:18642"))!
        backend = URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119"))!
    }

    /// How many `session.mutate` compress calls the mock has taken.
    func compressCalls() async throws -> Int {
        let answer = try await call("mock.mutate.log", [:])
        let calls = (answer["result"] as? [String: Any])?["calls"] as? [[String: Any]] ?? []
        return calls.filter { $0["operation"] as? String == "compress" }.count
    }

    /// One JSON-RPC call on the backend's socket, as the app's own calls go; its whole answer.
    func call(_ method: String, _ params: [String: any Sendable]) async throws -> [String: Any] {
        var socketURL = URLComponents(url: backend.appending(path: "api/ws"), resolvingAgainstBaseURL: false)!
        socketURL.scheme = socketURL.scheme == "https" ? "wss" : "ws"
        socketURL.queryItems = [URLQueryItem(name: "token", value: try await token())]
        let socket = URLSession.shared.webSocketTask(with: socketURL.url!)
        socket.resume()
        // A mock that never answers ends the wait after 10 s instead of holding up the run.
        let deadline = Task {
            try await Task.sleep(for: .seconds(10))
            socket.cancel(with: .goingAway, reason: nil)
        }
        defer {
            deadline.cancel()
            socket.cancel(with: .normalClosure, reason: nil)
        }
        let request = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": method, "params": params])
        try await socket.send(.string(String(decoding: request, as: UTF8.self)))
        // Events can come first; the answer is the message with this call's id and no method.
        while true {
            let data: Data
            switch try await socket.receive() {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            if let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               message["id"] as? Int == 1, message["method"] == nil {
                return message
            }
        }
    }

    /// The dashboard's session token, as its page hands it to the app (ungated mock).
    private func token() async throws -> String {
        let (data, _) = try await URLSession.shared.data(from: backend)
        let page = String(decoding: data, as: UTF8.self)
        guard let start = page.range(of: "__HERMES_SESSION_TOKEN__=\"")?.upperBound,
              let end = page[start...].firstIndex(of: "\"") else { throw URLError(.userAuthenticationRequired) }
        return String(page[start..<end])
    }
}
