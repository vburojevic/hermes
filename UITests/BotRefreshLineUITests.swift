import XCTest

/// The line above Bots already listed when the backend refuses Bot Mode's sign-in
/// (`docs/errors.md` §7.2 `bot.refreshSilent`, `bot.loadedHidden`), against the mock with Bot Mode
/// (`python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`). `POST
/// /api/mock/rotate-token` turns the refusal on and off. Each state is attached as a screenshot, on
/// iPad in landscape. Elsewhere: pass `HERMES_MOCK_GATEWAY=…` and `HERMES_MOCK_BACKEND=…` to
/// xcodebuild.
final class BotRefreshLineUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try await Self.refuse(false)
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        addTeardownBlock { try await Self.refuse(false) }
    }

    /// The card says why and asks the backend again: refused, it stays; taken, it closes and the
    /// Bots are back, with no other tap.
    @MainActor
    func testCheckAgainConnectsOnceTheSignInIsTaken() async throws {
        let app = try await launchRefused(as: "refused")
        line(app).tap()
        let check = app.buttons["Check Again"].firstMatch
        XCTAssertTrue(check.waitForExistence(timeout: 10), "the line opened no card")
        XCTAssertTrue(app.staticTexts["To fix it"].firstMatch.exists)
        attach("refused-card")

        check.tap()
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(check.waitForExistence(timeout: 10), "a refused check closed the card")

        try await Self.refuse(false)
        check.tap()
        XCTAssertTrue(check.waitForNonExistence(timeout: 20), "the card stayed after the check passed")
        XCTAssertTrue(line(app).waitForNonExistence(timeout: 20), "the line stayed after the check passed")
        XCTAssertTrue(bot(app).exists)
        attach("recovered")
    }

    /// The button on the line, and the one on the card, open Edit Gateway.
    @MainActor
    func testTheFixOpensEditGateway() async throws {
        let app = try await launchRefused(as: "refused")
        app.buttons["Edit Sign-In…"].firstMatch.tap()
        let title = app.navigationBars["Edit Gateway"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the line's button opened nothing")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10))

        line(app).tap()
        XCTAssertTrue(app.staticTexts["To fix it"].firstMatch.waitForExistence(timeout: 10))
        // The card's button; the ones on the lines are behind it.
        let fix = app.buttons.matching(identifier: "Edit Sign-In…").allElementsBoundByIndex.last { $0.isHittable }
        try XCTUnwrap(fix, "no fix on the card").tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10), "the card's button opened nothing")
        attach("edit-gateway")
    }

    // MARK: Helpers

    @MainActor
    private func launchRefused(as name: String) async throws -> XCUIApplication {
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", Self.setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", Self.backend.absoluteString,
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2", "-welcome.checklist.hidden", "YES", "-HERMES_OPEN", "bots",
        ]
        app.launch()
        XCTAssertTrue(bot(app).waitForExistence(timeout: 60), "the Bots never loaded")
        XCTAssertTrue(line(app).waitForNonExistence(timeout: 20))
        try await Self.refuse(true)
        XCTAssertTrue(line(app).waitForExistence(timeout: 30), "no line for the refused sign-in")
        XCTAssertTrue(app.buttons["Edit Sign-In…"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Retry"].exists)
        XCTAssertTrue(bot(app).exists, "the Bots listed before went away")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height, "not in landscape")
        }
        attach(name)
        return app
    }

    @MainActor
    private func line(_ app: XCUIApplication) -> XCUIElement {
        app.buttons["Couldn't refresh your Bots · Sign-in needed"].firstMatch
    }

    @MainActor
    private func bot(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Ops,'")).firstMatch
    }

    @MainActor
    private func attach(_ name: String) {
        Thread.sleep(forTimeInterval: 1)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private static var backend: URL { URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119"))! }

    private static func setting(_ key: String, _ fallback: String) -> String {
        let bundle = Bundle(for: BotRefreshLineUITests.self)
        return (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }

    /// Whether the backend turns away every sign-in, with the open sockets dropped so it shows.
    private static func refuse(_ refuse: Bool) async throws {
        var request = URLRequest(url: backend.appending(path: "api/mock/rotate-token"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["refuse": refuse, "close": refuse])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "rotate-token refused")
    }
}
