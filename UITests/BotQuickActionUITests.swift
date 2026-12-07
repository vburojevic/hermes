import XCTest

final class BotQuickActionUITests: XCTestCase {
    @MainActor
    func testHomeScreenActionsOpenTheirBotChatReadyToType() throws {
        continueAfterFailure = false
        let bundle = Bundle(for: BotQuickActionUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_OPEN", "bot:researcher", "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO",
            "-push.primeDeclines", "2", "-welcome.checklist.hidden", "YES",
        ]
        app.launch()
        let chatTitle = app.buttons["botChatTitle"]
        XCTAssertTrue(chatTitle.waitForExistence(timeout: 30))
        let researchTitle = NSPredicate(format: "label BEGINSWITH %@", "Research Buddy, ")
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: researchTitle, object: chatTitle)],
                                     timeout: 15), .completed)

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCUIDevice.shared.press(.home)
        let icon = springboard.icons["Hermes Dev"]
        XCTAssertTrue(icon.waitForExistence(timeout: 10))
        icon.press(forDuration: 1)
        XCTAssertTrue(springboard.buttons["Message Research Buddy"].waitForExistence(timeout: 5))
        springboard.buttons["Message Hermes"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 15), "The shortcut should focus the composer")
        XCTAssertTrue(chatTitle.label.hasPrefix("Hermes, "))
    }
}
