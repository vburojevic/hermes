import XCTest

/// Layouts that follow the window turning (`docs/voice.md` §4.5, `docs/inspector.md` §1): a
/// phone-sized window in landscape puts Talk's call beside the face, a wide window shows Talk as
/// the panel beside the chat, and the Inspector's column keeps + in its bar. Each test turns the
/// device and skips on windows its layout isn't for, so it runs on any simulator.
/// Start the mock first:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`.
final class DuoLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Compact height (a phone's landscape, the iPhone Duo's outer display turned): the face takes
    /// a 200 pt column on the left and the call sits to its right, so the controls are centered
    /// right of the window's middle rather than on it.
    @MainActor
    func testTalkSitsBesideTheFaceInLandscape() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(["-HERMES_TALK_TO", "hermes"])
        let window = app.windows.firstMatch.frame
        try XCTSkipIf(window.height >= 500, "a window this tall keeps the call under the face")

        let end = app.buttons["End call"]
        XCTAssertTrue(end.waitForExistence(timeout: 60), "no call")
        let mute = app.buttons.matching(NSPredicate(format: "label == 'Mute' OR label == 'Unmute'")).firstMatch
        XCTAssertTrue(mute.waitForExistence(timeout: 10), "no Mute button")
        settle(end)
        attach("talk-landscape")
        let controls = (mute.frame.midX + end.frame.midX) / 2
        XCTAssertGreaterThan(controls, window.midX + 40, "the controls are centered on the window: the call is under the face")
        end.tap()
    }

    /// A regular-width window wider than tall (iPad landscape, the iPhone Duo's inner display
    /// turned): the call is the panel beside the chat, not a full-screen cover.
    @MainActor
    func testTalkIsThePanelInAWideWindow() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch(["-HERMES_TALK_TO", "hermes"])
        let window = app.windows.firstMatch.frame
        // A phone turned sideways is wide but compact: its call stays full screen, beside the face.
        try XCTSkipIf(window.width < 700 || window.height < 500, "a phone-sized window shows the call full screen")

        let panel = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Talking with'")).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 60), "no Talk panel")
        settle(panel)
        attach("talk-panel-landscape")
        XCTAssertLessThan(panel.frame.width, window.width * 0.7, "the call covers the window")
        let end = app.buttons["End call"]
        if end.exists { end.tap() }
    }

    /// The Inspector beside the chat in a wide window keeps + (Open in Inspector) in its bar; it
    /// folds into the … menu only on a column narrower than 585 pt (`WindowLayout`).
    @MainActor
    func testTheInspectorColumnKeepsNewTabInItsBar() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { XCUIDevice.shared.orientation = .portrait }
        let app = launch([])
        let window = app.windows.firstMatch.frame
        // A phone turned sideways is wide but compact: its Inspector is a sheet.
        try XCTSkipIf(window.width < 700 || window.height < 500, "a phone-sized window shows the Inspector as a sheet")

        try openChat(in: app)
        let show = app.buttons["Show Inspector"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 10), "no Show Inspector button")
        show.tap()
        let strip = app.descendants(matching: .any)["Inspector tabs"].firstMatch
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "no Inspector tab strip")
        settle(strip)
        attach("inspector-column-landscape")
        let add = strip.buttons["Open in Inspector"]
        XCTAssertTrue(add.exists && add.isHittable, "+ isn't in the column's bar")
        XCTAssertTrue(strip.buttons["More"].exists, "no … menu in the column's bar")
    }

    // MARK: Helpers

    /// The chat the navigation tests use; it came from the terminal, so it shows under All Chats.
    @MainActor
    private func openChat(in app: XCUIApplication) throws {
        let chats = app.buttons["Chats"].firstMatch
        if chats.waitForExistence(timeout: 60) { chats.tap() }
        let filter = app.buttons["inbox.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 60), "no filter button")
        filter.tap()
        let all = app.buttons["All Chats"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "no All Chats in the filter")
        all.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Hermes app in SwiftUI'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60), "no chat row")
        row.tap()
    }

    /// Waits until the element can be tapped and its frame holds still between two checks, so the
    /// window has finished turning before the test reads its geometry.
    @MainActor
    private func settle(_ element: XCUIElement, timeout: TimeInterval = 10) {
        var last = CGRect.null
        let still = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                guard element.isHittable else { return false }
                let frame = element.frame
                defer { last = frame }
                return frame == last
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [still], timeout: timeout), .completed, "the layout didn't settle")
    }

    @MainActor
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let bundle = Bundle(for: DuoLayoutUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2",
            // The simulator has no microphone: a quiet room until a clip far past the test's end.
            "-HERMES_VOICE_INPUT", setting("HermesVoiceClips", "") + "/weekly.m4a@600",
        ] + arguments
        app.launch()
        // The ask to install the app's plugin, on a fresh install.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }
        return app
    }
}
