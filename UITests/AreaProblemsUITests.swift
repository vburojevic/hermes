import XCTest

/// The areas around chats, notifications, widgets and Passwords say what failed (`docs/errors.md`
/// §13, §14.4-14.5, §15.5), against the mock. Start it first: `python3 -I Tools/mock-hermes/backend.py --port 19119
/// --gateway-port 18642`. Each test attaches its screens as `<device>-<what>`; on iPad they run in
/// landscape.
final class AreaProblemsUITests: XCTestCase {
    private let mock = AreaProblemsMock()

    override func setUp() async throws {
        // Each screen is attached before its checks, so a failing run still records every screen.
        continueAfterFailure = true
        await MainActor.run {
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        }
    }

    override func tearDown() async throws {
        // A failed test leaves no failure behind in the mocks.
        _ = try? await mock.fail(mock.gateway, [:])
        _ = try? await mock.fail(mock.backend, [:])
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    /// The gateway's task list answers 503 while everything else answers: Tasks says it couldn't
    /// load them, with the short cause and Try Again, never raw text.
    @MainActor
    func testTasksThatDidntLoadSayWhy() async throws {
        let status = try await mock.fail(mock.gateway, ["status": 503, "path": "/api/jobs"])
        XCTAssertEqual(status, 200, "the mock didn't take it (restart it after pulling)")
        let app = launch("-HERMES_OPEN", "tasks")
        let card = element(in: app, beginsWith: "Couldn't load tasks")
        _ = card.waitForExistence(timeout: 30)
        try await Task.sleep(for: .seconds(2))
        attach("tasks-load")
        XCTAssertTrue(card.exists, "Tasks didn't say it couldn't load them")
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.exists, "no Try Again")
        XCTAssertFalse(element(in: app, contains: "couldn't be read because").exists, "raw system text on the card")

        _ = try await mock.fail(mock.gateway, [:])
        let again = app.buttons["Try Again"].firstMatch
        guard again.exists else { return }
        again.tap()
        XCTAssertTrue(card.waitForNonExistence(timeout: 20), "Try Again didn't read the list again")
        attach("tasks-again")
    }

    /// Deny on an approval's notification while Bot Mode is down: the notice that follows says the
    /// answer didn't go out and why, never "Already answered". A simulator without a window never
    /// draws the banner, so the Debug build shows the notice's own words in the app as well.
    @MainActor
    func testANotificationAnswerThatDidntGoOutSaysSo() async throws {
        // Bot Mode is down before the answer goes out, so the socket refuses it rather than the
        // mock finding the request already settled.
        let status = try await mock.fail(mock.backend, ["status": 503, "close": 1011, "seconds": 90])
        XCTAssertEqual(status, 200, "the mock didn't take it")
        let app = launch("-HERMES_PUSH_OPEN", "answer:20261013_141500_site01")
        let notice = app.alerts.firstMatch
        _ = notice.waitForExistence(timeout: 60)
        attach("answer-failed")
        XCTAssertTrue(notice.label.contains("didn't go out"), "no notice that the answer didn't go out: \(notice.label)")
        XCTAssertFalse(element(in: app, contains: "Already answered").exists)
        app.terminate()
    }

    /// An approval widget's answer while Bot Mode is down stays on the device: the widget says
    /// "Not sent." with why, and offers Try Again (§13.3 `widget.cantSend`).
    @MainActor
    func testAWidgetAnswerThatStayedSaysWhy() async throws {
        let app = launch("-HERMES_OPEN", "bot:default", "-HERMES_SEND", "widget silent", "-HERMES_SEND_AFTER", "6")
        // Wait for the new widget's own Publish button: the chat can still hold an expired widget
        // from an earlier run, with the same title and no buttons.
        let publish = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Publish")).firstMatch
        XCTAssertTrue(publish.waitForExistence(timeout: 90), "no approval widget")
        try await Task.sleep(for: .seconds(2))
        let status = try await mock.fail(mock.backend, ["status": 503, "close": 1011, "seconds": 120])
        XCTAssertEqual(status, 200, "the mock didn't take it")
        try await Task.sleep(for: .seconds(3))
        // The Reconnecting… line can scroll the chat on iPad, leaving the widget out of view.
        var swipes = 0
        while !(publish.exists && publish.isHittable), swipes < 4 {
            if publish.exists, publish.frame.minY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
            swipes += 1
            _ = publish.waitForExistence(timeout: 2)
        }
        guard publish.exists else { return XCTFail("no Publish") }
        publish.tap()
        let line = element(in: app, beginsWith: "Not sent.")
        _ = line.waitForExistence(timeout: 20)
        try await Task.sleep(for: .seconds(1))
        attach("widget-not-sent")
        XCTAssertTrue(line.exists, "the widget didn't say why the answer stayed")
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.exists, "no Try Again")
    }

    /// Send a Test Notification while Bot Mode is down: the gateway's page says the test didn't
    /// arrive and why (§13.1 `push.testFailed`).
    @MainActor
    func testATestNotificationThatDidntArriveSaysWhy() async throws {
        let app = launch("-HERMES_PUSH_OPEN", "settings")
        // The page's own list: on iPhone the chats behind the sheet have rows named Hermes too.
        let page = app.collectionViews.containing(NSPredicate(format: "label BEGINSWITH %@", "Show Message Text")).firstMatch
        let gateway = page.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Hermes")).firstMatch
        // A fresh install hasn't asked for notifications yet: the gateways show once they're on.
        let turnOn = app.buttons["Turn On Notifications"].firstMatch
        if turnOn.waitForExistence(timeout: 15) {
            // The system's ask can be slow to come up on a fresh simulator, or miss the first tap.
            let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
            var tries = 0
            while turnOn.exists, tries < 3 {
                turnOn.tap()
                tries += 1
                if allow.waitForExistence(timeout: 15) { allow.tap(); break }
            }
        }
        // The Gateways section is the page's last, below the fold in a lazy list.
        var swipes = 0
        while !gateway.waitForExistence(timeout: 5), swipes < 6 {
            app.swipeUp()
            swipes += 1
        }
        try await Task.sleep(for: .seconds(1))
        attach("push-settings")
        // A simulator Apple hasn't given a push address yet shows the gateway as waiting for one,
        // and its page doesn't open until it has.
        let waiting = element(in: app, contains: "push address")
        if waiting.exists { _ = waiting.waitForNonExistence(timeout: 30) }
        guard !element(in: app, contains: "Set Up").exists, !waiting.exists else {
            throw XCTSkip("This simulator has no push address, so the gateway's page can't open")
        }
        guard gateway.exists else { return XCTFail("no gateway on the Notifications page") }
        gateway.tap()
        let send = app.buttons["Send a Test Notification"].firstMatch
        guard send.waitForExistence(timeout: 10) else { return XCTFail("the gateway's page didn't open") }
        _ = try await mock.fail(mock.backend, ["status": 503, "close": 1011, "seconds": 60])
        try await Task.sleep(for: .seconds(3))
        send.tap()
        let line = element(in: app, beginsWith: "The test didn't")
        _ = line.waitForExistence(timeout: 20)
        attach("push-test-failed")
        XCTAssertTrue(line.exists, "no line saying why the test didn't arrive")
    }

    /// An unlock whose connection drops before Hermes ran it says the manager didn't unlock and
    /// why, never that the password was wrong (§15.5 `pw.unlock`).
    @MainActor
    func testAPasswordsUnlockThatDidntReachHermesSaysWhy() async throws {
        _ = try await mock.post(mock.backend, "api/mock/vault", ["onepassword": "locked"])
        let app = launch("-HERMES_OPEN", "settings", "-HERMES_PASSWORDS", "unlock:onepassword")
        let field = app.secureTextFields.firstMatch
        // The flag opens the sheet only when Passwords loaded after Bot Mode connected; otherwise
        // 1Password's own Unlock does.
        if !field.waitForExistence(timeout: 20) {
            let row = app.buttons["Unlock 1Password"].firstMatch
            guard row.waitForExistence(timeout: 20) else { return XCTFail("no Unlock on 1Password") }
            row.tap()
        }
        guard field.waitForExistence(timeout: 20) else { return XCTFail("the Unlock sheet didn't open") }
        _ = try await mock.post(mock.backend, "api/mock/lose-answer", ["method": "vault.unlock", "taken": false])
        field.tap()
        field.typeText("correct horse")
        let unlock = app.buttons["Unlock"].firstMatch
        guard unlock.exists else { return XCTFail("no Unlock") }
        unlock.tap()
        let line = element(in: app, beginsWith: "1Password didn't unlock.")
        _ = line.waitForExistence(timeout: 30)
        try await Task.sleep(for: .seconds(1))
        attach("passwords-unlock")
        XCTAssertTrue(line.exists, "the sheet didn't say why 1Password didn't unlock")
        XCTAssertFalse(element(in: app, contains: "didn't unlock 1Password").exists, "read as a wrong password")
    }

    /// Restore All whose connection drops before Hermes ran it: the alert says the files weren't
    /// put back and why, and offers Try Again (§14.5 `ckpt.restore`).
    @MainActor
    func testACheckpointRestoreThatDidntReachHermesOffersTryAgain() async throws {
        let app = launch("-HERMES_OPEN", "chat:prj_undo", "-HERMES_CHECKPOINTS", "restore-all")
        let restore = app.buttons.matching(NSPredicate(format: "label IN %@", ["Restore All", "Undo Turn"])).firstMatch
        guard restore.waitForExistence(timeout: 60) else { return XCTFail("the restore sheet didn't open") }
        try await Task.sleep(for: .seconds(1))
        _ = try await mock.post(mock.backend, "api/mock/lose-answer", ["method": "rollback.restore", "taken": false])
        restore.tap()
        let alert = app.alerts.firstMatch
        _ = alert.waitForExistence(timeout: 30)
        try await Task.sleep(for: .seconds(1))
        attach("checkpoint-restore")
        XCTAssertTrue(alert.label.hasPrefix("Hermes couldn't put the files back."), "the alert: \(alert.label)")
        XCTAssertTrue(alert.buttons["Try Again"].exists, "no Try Again")
        if alert.buttons["OK"].exists { alert.buttons["OK"].tap() }
    }

    /// The Board while the backend answers 503: the problem card with the short cause and Try
    /// Again (§14.5 `board.load`).
    @MainActor
    func testABoardThatDidntLoadSaysWhy() async throws {
        let status = try await mock.fail(mock.backend, ["status": 503, "path": "/api/plugins/kanban/"])
        XCTAssertEqual(status, 200, "the mock didn't take it")
        let app = launch("-HERMES_OPEN", "board:p_4f2a9c1e")
        let card = element(in: app, beginsWith: "Couldn't load cards")
        _ = card.waitForExistence(timeout: 60)
        try await Task.sleep(for: .seconds(2))
        attach("board-load")
        XCTAssertTrue(card.exists, "the Board didn't say it couldn't load")
        XCTAssertTrue(app.buttons["Try Again"].firstMatch.exists, "no Try Again")
        XCTAssertFalse(element(in: app, contains: "couldn't be read because").exists, "raw system text on the card")
    }

    // MARK: Helpers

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
    private func element(in app: XCUIApplication, beginsWith prefix: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func element(in app: XCUIApplication, contains text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
}

/// The mock gateway and backend (`Tools/mock-hermes`).
private struct AreaProblemsMock: Sendable {
    let gateway: URL
    let backend: URL
    let key = "dev-key-0123456789abcdef"

    init() {
        let bundle = Bundle(for: AreaProblemsUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        gateway = URL(string: setting("HermesMockGateway", "http://127.0.0.1:18642"))!
        backend = URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119"))!
    }

    /// `POST /api/mock/fail` on one mock; `[:]` puts it back. Its status.
    func fail(_ server: URL, _ body: [String: any Sendable]) async throws -> Int? {
        try await post(server, "api/mock/fail", body)
    }

    /// A mock-only switch on one mock. Its status. Every switch but `fail` sits behind the
    /// backend's session token, as the app's own calls do.
    func post(_ server: URL, _ path: String, _ body: [String: any Sendable]) async throws -> Int? {
        var request = URLRequest(url: server.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if path != "api/mock/fail" { request.setValue(try await token(), forHTTPHeaderField: "X-Hermes-Session-Token") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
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
