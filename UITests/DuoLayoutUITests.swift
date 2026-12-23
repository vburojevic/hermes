import XCTest

/// Layouts that follow the window turning (`docs/voice.md` §4.5, `docs/inspector.md` §1): a
/// phone-sized window in landscape puts Talk's call beside the face, a wide window shows Talk as
/// the panel beside the chat, and the Inspector's column keeps + in its bar unless it is narrow.
/// Each test turns the device, except an iPhone Duo, which is folded and turned from the shell
/// before the run (`docs/iphone-duo-design.md` §7), and skips on windows its layout isn't for, so
/// it runs on any simulator.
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
        let app = launchTurned(["-HERMES_TALK_TO", "hermes"])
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
        let app = launchTurned(["-HERMES_TALK_TO", "hermes"])
        let window = app.windows.firstMatch.frame
        // A phone turned sideways is wide but compact: its call stays full screen, beside the face.
        try XCTSkipIf(window.width < 700 || window.height < 500, "a phone-sized window shows the call full screen")

        let panel = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Talking with'")).firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 60), "no Talk panel")
        // The panel itself is a container whose middle is the face, so the wait is on a control
        // a person taps, as in the other Talk tests.
        let end = app.buttons["End call"]
        XCTAssertTrue(end.waitForExistence(timeout: 10), "no End call")
        settle(end)
        attach("talk-panel-landscape")
        XCTAssertLessThan(panel.frame.width, window.width * 0.7, "the call covers the window")
        end.tap()
    }

    /// The Inspector is a column beside the chat in a wide window, the sidebar's included (the
    /// window decides, not the chat). It keeps + (Open in Inspector) in its bar, and folds it into
    /// the … menu as New Tab only on a column narrower than 585 pt, as on the iPhone Duo's inner
    /// display (`WindowLayout.inspectorFoldsNewTab`, `docs/iphone-duo-design.md` §3).
    @MainActor
    func testTheInspectorColumnKeepsNewTabInItsBar() throws {
        let app = launchTurned([])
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
        // A sheet's tab row has no … menu: this is the column.
        let more = strip.buttons["More"]
        XCTAssertTrue(more.exists, "no … menu in the bar: the Inspector isn't the column")
        // The tab row sits 8 pt in from each side of the column.
        let column = strip.frame.width + 16
        let add = strip.buttons["Open in Inspector"]
        guard column < 585 else {
            XCTAssertTrue(add.exists && add.isHittable, "+ isn't in the \(Int(column)) pt column's bar")
            return
        }
        XCTAssertFalse(add.exists, "+ stays in the \(Int(column)) pt column's bar")
        more.tap()
        XCTAssertTrue(app.buttons["New Tab"].waitForExistence(timeout: 5), "no New Tab in the … menu")
        attach("inspector-column-new-tab")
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

    /// Launches the app with the device turned to landscape. An iPhone Duo's window is left as the
    /// shell posed it: setting the orientation there doesn't turn the outer display, and the
    /// inner display already stands wide when it is open or in the book.
    @MainActor
    private func launchTurned(_ arguments: [String]) -> XCUIApplication {
        let app = launch(arguments)
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30), "no window")
        guard !isDuoWindow(window.frame.size) else { return app }
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let turned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { window.frame.width > window.frame.height }
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [turned], timeout: 10), .completed, "the window didn't turn")
        return app
    }

    /// The iPhone Duo's displays (`docs/iphone-duo-design.md` §1): outer 466 × 678 pt, inner
    /// 669 × 951, and a Split View half (`isDuoSplitHalf`).
    private func isDuoWindow(_ size: CGSize) -> Bool {
        let long = max(size.width, size.height)
        let short = min(size.width, size.height)
        return (abs(long - 951) <= 6 && abs(short - 669) <= 6)
            || (abs(long - 678) <= 4 && abs(short - 466) <= 4)
            || isDuoSplitHalf(size)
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
            "-HERMES_RESET_INBOX", "YES", "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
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
