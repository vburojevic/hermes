import XCTest

/// Hermes 1.0's gateway relay (`docs/setup.md` §4.25, `docs/errors.md` §7.5) and the restart warning,
/// against the mock started with `--session-relay`: `python3 -I Tools/mock-hermes/backend.py --port 19119
/// --gateway-port 18642 --session-relay`. Each test attaches its screens as `<device>-<what>`; on iPad
/// they run in landscape.
final class GatewayRelayUITests: XCTestCase {
    private let mock = GatewayRelayMock()

    override func setUp() async throws {
        continueAfterFailure = true
        await MainActor.run {
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        }
    }

    override func tearDown() async throws {
        // The next test finds the relay ready and nothing running.
        _ = try? await mock.post("api/mock/relay", [:])
        _ = try? await mock.post("api/mock/active-agents", ["count": 0])
        _ = try? await mock.post("api/mock/fail", [:])
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// Settings → Setup's "Chats on the gateway" page says each state the backend reports.
    @MainActor
    func testChatsOnTheGatewaySaysEachState() async throws {
        let states: [(state: String, says: String)] = [
            ("unavailable", "gateway stopped and couldn't restart"),
            ("starting", "is starting its gateway"),
            ("local", "chats run in Hermes's backend for now"),
            ("ready", "Chats run on"),
        ]
        for (state, says) in states {
            let status = try await mock.post("api/mock/relay", ["state": state])
            XCTAssertEqual(status, 200, "the mock didn't take \(state) (start it with --session-relay)")
            let app = launch("-HERMES_OPEN", "settings", "-HERMES_SETTINGS_SETUP", "relay")
            let line = element(in: app, contains: says)
            _ = line.waitForExistence(timeout: 30)
            try await Task.sleep(for: .seconds(1))
            attach("relay-\(state)")
            XCTAssertTrue(line.exists, "the \(state) page doesn't say \"\(says)\"")
            if state != "ready" {
                // At the largest text sizes Check Again sits below the fold, in a lazy list.
                let checkAgain = app.buttons["Check Again"].firstMatch
                var swipes = 0
                while !checkAgain.waitForExistence(timeout: 3), swipes < 6 {
                    app.swipeUp()
                    swipes += 1
                }
                XCTAssertTrue(checkAgain.exists, "no Check Again on \(state)")
            }
            app.terminate()
        }
    }

    /// Bot Mode refused with 4513 shows the gateway's own card, never a generic connection error.
    @MainActor
    func testBotModeSaysTheGatewayIsntRunning() async throws {
        _ = try await mock.post("api/mock/relay", ["state": "unavailable"])
        let app = launch("-HERMES_OPEN", "bot:default")
        let card = element(in: app, contains: "gateway isn't running")
        _ = card.waitForExistence(timeout: 30)
        try await Task.sleep(for: .seconds(1))
        attach("bot-4513")
        XCTAssertTrue(card.exists, "Bot Mode didn't say the gateway isn't running")
    }

    /// /restart while replies run asks first, says how many, and Cancel leaves the gateway alone.
    @MainActor
    func testRestartAsksWhileRepliesRun() async throws {
        _ = try await mock.post("api/mock/active-agents", ["count": 2])
        let app = launch("-HERMES_OPEN", "bot:default", "-HERMES_SEND", "/restart")
        let alert = app.alerts["Restart the gateway?"]
        _ = alert.waitForExistence(timeout: 30)
        try await Task.sleep(for: .seconds(1))
        attach("restart-warning")
        XCTAssertTrue(alert.exists, "no restart warning")
        XCTAssertTrue(element(in: alert, contains: "2 replies are running").exists, "the warning doesn't count the replies")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "Cancel didn't close the warning")
    }

    /// Try Again on a plugin's restart that failed asks again while replies run (`docs/plugins.md`),
    /// like the first Restart Gateway did. A Git link ending in `-needs-restart` installs a plugin
    /// whose notes ask for a restart; a fresh name each run, since the mock refuses a second install.
    @MainActor
    func testTryAgainOnAFailedRestartWarnsAgain() async throws {
        // Each step needs the one before it, so a miss ends the test there rather than waiting out
        // the timeouts after it.
        _ = try await mock.post("api/mock/active-agents", ["count": 2])
        let app = launch("-HERMES_PLUGINS_ASKED", "YES", "-HERMES_OPEN", "settings", "-HERMES_APPS_TOOLS", "plugins")

        // The link sits below the plugins list, which builds its rows only as they scroll in, so
        // the list is swiped until the link is on screen. Off screen its activation point is
        // invalid and isHittable fails the test rather than answering, so this compares frames.
        let list = app.collectionViews.containing(NSPredicate(format: "label BEGINSWITH 'Installed'")).firstMatch
        guard list.waitForExistence(timeout: 30) else { return XCTFail("the plugins page has no installed list") }
        let installFromGit = app.buttons["Install from a Git Link…"].firstMatch
        let window = app.windows.firstMatch
        var swipes = 0
        while !(installFromGit.exists && window.frame.insetBy(dx: 0, dy: 60).contains(installFromGit.frame)), swipes < 10 {
            list.swipeUp(velocity: .slow)
            swipes += 1
        }
        guard installFromGit.exists else { return XCTFail("the plugins page has no Install from a Git Link") }
        installFromGit.tap()
        // In a Form the field reads as its prompt, not its "Git link" label.
        let link = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'https://'")).firstMatch
        guard link.waitForExistence(timeout: 10) else { return XCTFail("Install from Git didn't open") }
        link.tap()
        link.typeText("https://github.com/example/try-again-\(UUID().uuidString.prefix(8).lowercased())-needs-restart")
        app.navigationBars["Install from Git"].buttons["Install"].tap()

        let restartGateway = app.buttons["Restart Gateway"].firstMatch
        guard restartGateway.waitForExistence(timeout: 30) else { return XCTFail("the plugin's notes don't offer Restart Gateway") }
        _ = try await mock.post("api/mock/fail", ["status": 500, "path": "/api/gateway/restart"])
        restartGateway.tap()

        let warning = app.alerts["Restart the gateway?"]
        guard warning.waitForExistence(timeout: 15) else { return XCTFail("no restart warning before the first restart") }
        attach("try-again-1-warning")
        warning.buttons["Restart"].tap()

        let tryAgain = app.alerts.buttons["Try Again"].firstMatch
        guard tryAgain.waitForExistence(timeout: 15) else { return XCTFail("the failed restart doesn't offer Try Again") }
        try await Task.sleep(for: .seconds(1))
        attach("try-again-2-failed")
        tryAgain.tap()

        guard warning.waitForExistence(timeout: 15) else { return XCTFail("Try Again restarted without the warning") }
        try await Task.sleep(for: .seconds(1))
        attach("try-again-3-warning")
        XCTAssertTrue(element(in: warning, contains: "2 replies are running").exists, "the warning doesn't count the replies")
        warning.buttons["Cancel"].tap()
        XCTAssertTrue(warning.waitForNonExistence(timeout: 5), "Cancel didn't close the warning")
    }

    @MainActor
    private func launch(_ flags: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", mock.gateway.absoluteString, "-HERMES_BOOTSTRAP_KEY", mock.key,
            "-HERMES_BOOTSTRAP_BACKEND", mock.backend.absoluteString,
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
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
    private func element(in root: XCUIElement, contains text: String) -> XCUIElement {
        root.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}

/// The mock gateway and backend (`Tools/mock-hermes`).
private struct GatewayRelayMock: Sendable {
    let gateway: URL
    let backend: URL
    let key = "dev-key-0123456789abcdef"

    init() {
        let bundle = Bundle(for: GatewayRelayUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        gateway = URL(string: setting("HermesMockGateway", "http://127.0.0.1:18642"))!
        backend = URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119"))!
    }

    /// A `POST` to one of the backend's `/api/mock/…` switches, which take no session token. Its status.
    func post(_ path: String, _ body: [String: any Sendable]) async throws -> Int? {
        var request = URLRequest(url: backend.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }
}
