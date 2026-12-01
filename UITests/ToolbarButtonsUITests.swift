import XCTest

/// The buttons in a chat's toolbar answer a tap, whether or not a tip hangs off them
/// (`hermesTip`). Wrapped by a popover tip, the button that showed the chat list and a Bot Chat's
/// title once did nothing on iPhone. Start the mock first:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`.
final class ToolbarButtonsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTheBackButtonShowsTheListFromABotChat() throws {
        let app = launch(["-HERMES_OPEN", "bot:researcher"])
        XCTAssertTrue(app.buttons["botChatTitle"].waitForExistence(timeout: 60), "the Bot Chat didn't open")
        try expectTheBackButtonShowsTheList(app)
    }

    @MainActor
    func testTheBackButtonShowsTheListFromAHermesChat() throws {
        let app = launch(["-HERMES_SEND", "hello there"])
        let sent = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'hello there'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 60), "the chat didn't open")
        try expectTheBackButtonShowsTheList(app)
    }

    @MainActor
    func testTheBotsTitleOpensItsSettings() throws {
        let app = launch(["-HERMES_OPEN", "bot:researcher"])
        let title = app.buttons["botChatTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 60), "no Bot title")
        Thread.sleep(forTimeInterval: 2)
        title.tap()
        XCTAssertTrue(app.navigationBars["Edit Bot"].waitForExistence(timeout: 5), "the title didn't open Edit Bot")
    }

    /// A tip still shows where it did (from a fresh start, one an hour), and once put away the
    /// button under it works.
    @MainActor
    func testATipStillShowsAndGivesWay() throws {
        let app = launch(["-HERMES_OPEN", "bot:researcher"], tips: "reset")
        let gotIt = app.buttons["Got It"]
        XCTAssertTrue(gotIt.waitForExistence(timeout: 60), "no tip")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "toolbar-tip"
        attachment.lifetime = .keepAlways
        add(attachment)
        gotIt.tap()
        XCTAssertTrue(gotIt.waitForNonExistence(timeout: 5), "the tip didn't go")
        try expectTheBackButtonShowsTheList(app)
    }

    // MARK: The bar's order (docs/design-to-swiftui.md §6)

    /// A group chat's bar keeps Activity, then Group settings, by those names: across a horizontal
    /// bar, or down the iPhone Duo's vertical bar on its outer display.
    @MainActor
    func testTheGroupChatBarKeepsActivityThenGroupSettings() throws {
        let app = launch(["-HERMES_OPEN", "group:launch-crew"])
        let activity = app.buttons["Activity"].firstMatch
        let settings = app.buttons["Group settings"].firstMatch
        XCTAssertTrue(activity.waitForExistence(timeout: 60), "no Activity in the group chat's bar")
        XCTAssertTrue(settings.waitForExistence(timeout: 5), "no Group settings in the group chat's bar")
        attachScreenshot(named: "group-chat-bar")
        try expectInBarOrder([activity, settings], names: ["Activity", "Group settings"])
    }

    /// The Board's bar always has New Card. Filter joins it where the bar has room: a regular-width
    /// window, or the vertical bar, where New Card is pinned right under Back and Filter follows.
    @MainActor
    func testTheBoardBarPinsNewCardAndOffersFilterWhereThereIsRoom() throws {
        try expectTheBoardBar(launch(["-HERMES_OPEN", "board:p_4f2a9c1e"]), shot: "board-bar")
    }

    /// The same on an iPad turned to landscape, where the bar stays horizontal and regular.
    @MainActor
    func testTheBoardBarInLandscapeOnIPad() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "an iPad's landscape window")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(["-HERMES_OPEN", "board:p_4f2a9c1e"])
        // Without the turn, this would only repeat the portrait check.
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 60), "no window")
        XCTAssertGreaterThan(window.frame.width, window.frame.height, "the iPad didn't turn to landscape")
        try expectTheBoardBar(app, shot: "board-bar-landscape")
    }

    @MainActor
    private func expectTheBoardBar(_ app: XCUIApplication, shot: String) throws {
        let newCard = app.buttons["New Card"].firstMatch
        XCTAssertTrue(newCard.waitForExistence(timeout: 60), "no New Card in the Board's bar")
        let filter = app.buttons["Show cards for"].firstMatch
        attachScreenshot(named: shot)
        switch expectedBar {
        case .vertical:
            XCTAssertTrue(filter.waitForExistence(timeout: 5), "no Filter in the vertical bar")
            try expectInBarOrder([newCard, filter], names: ["New Card", "Filter"])
        case .compact:
            // A compact horizontal bar keeps New Card alone, as before.
            XCTAssertFalse(filter.waitForExistence(timeout: 3), "Filter crowded the compact bar")
        case .regular:
            XCTAssertTrue(filter.waitForExistence(timeout: 5), "no Filter in the regular-width bar")
            try expectInBarOrder([filter, newCard], names: ["Filter", "New Card"])
        }
    }

    // MARK: Helpers

    /// The detail's bar this run expects. A phone's window is compact and an iPad's regular unless
    /// `TEST_RUNNER_HERMES_EXPECT_BAR` says otherwise: `vertical` on the iPhone Duo's outer
    /// display, where the bar runs down the side, `regular` on its inner display in portrait.
    private enum ExpectedBar: String {
        case compact, regular, vertical
    }

    @MainActor
    private var expectedBar: ExpectedBar {
        if let raw = ProcessInfo.processInfo.environment["HERMES_EXPECT_BAR"], let bar = ExpectedBar(rawValue: raw) {
            return bar
        }
        return UIDevice.current.userInterfaceIdiom == .pad ? .regular : .compact
    }

    /// The items come in this order: top to bottom in one column down a vertical bar, leading to
    /// trailing along one row of a horizontal bar.
    @MainActor
    private func expectInBarOrder(_ items: [XCUIElement], names: [String]) throws {
        let frames = items.map(\.frame)
        for (index, pair) in zip(frames, frames.dropFirst()).enumerated() {
            let (first, second) = pair
            let order = "\(names[index]) before \(names[index + 1])"
            if expectedBar == .vertical {
                XCTAssertEqual(first.midX, second.midX, accuracy: 4, "\(order): not one column down the side")
                XCTAssertLessThan(first.midY, second.midY, "\(order): not top to bottom")
            } else {
                XCTAssertEqual(first.midY, second.midY, accuracy: 4, "\(order): not one row across the top")
                XCTAssertLessThan(first.midX, second.midX, "\(order): not leading to trailing")
            }
        }
    }

    @MainActor
    private func attachScreenshot(named name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func expectTheBackButtonShowsTheList(_ app: XCUIApplication) throws {
        // iPad shows the list beside the chat; only iPhone pushes the chat over it.
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom == .pad, "no back button on iPad")
        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 30), "no back button")
        // Settled first: the screen it's on can still be coming in.
        Thread.sleep(forTimeInterval: 2)
        back.tap()
        XCTAssertTrue(app.buttons["sidebar.compose"].firstMatch.waitForExistence(timeout: 5),
                      "the back button didn't return to the chat list")
    }

    @MainActor
    private func launch(_ arguments: [String], tips: String = "hide") -> XCUIApplication {
        let bundle = Bundle(for: ToolbarButtonsUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_TIPS", tips, "-HERMES_WHATS_NEW", "NO", "-push.primeDeclines", "2",
        ] + arguments
        app.launch()
        return app
    }
}
