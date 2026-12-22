import XCTest

/// The iPad's Review Desk (`docs/inspector.md` §1a): in landscape the Inspector docks beside the
/// chat at 50 / 50, widens to Wide Desk, expands to full screen over the chat and docks again,
/// keeping the source turn's card and the chat's draft; in portrait it collapses to one sheet.
/// Each test skips on windows its layout isn't for, so the suite runs on any simulator.
/// Start the mock first:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`.
final class ReviewDeskUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// 50 / 50, Wide Desk, full screen and back: the desk's column grows, full screen hides the
    /// chat from VoiceOver and taps, and docking again brings back the chat with its draft.
    @MainActor
    func testTheDeskDocksWidensExpandsAndDocksAgain() throws {
        let app = launch(["-HERMES_SEND", "many edits", "-HERMES_SHOW_CHANGES", "25",
                          "-HERMES_TYPE", "Keep the old flag", "-HERMES_TYPE_AFTER", "12"])
        try turnToLandscape(app)

        let bar = app.descendants(matching: .any)["Inspector width"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 90), "no desk controls beside the chat")
        let balanced = bar.buttons["50 / 50"]
        let wide = bar.buttons["Wide Desk"]
        let expand = bar.buttons["Expand to full screen"]
        XCTAssertTrue(balanced.isSelected, "the desk doesn't open at 50 / 50")
        let source = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Back to Turn'")).firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 10), "no source turn card in the desk")
        let window = app.windows.firstMatch.frame
        settle(bar)
        attach("desk-5050")
        let halfWidth = bar.frame.width

        wide.tap()
        settle(bar)
        attach("desk-wide")
        XCTAssertTrue(wide.isSelected, "Wide Desk isn't selected")
        XCTAssertGreaterThan(bar.frame.width, halfWidth + 20, "Wide Desk didn't widen the desk")
        XCTAssertLessThan(bar.frame.maxX - bar.frame.width, window.maxX, "the desk left the window")

        expand.tap()
        let dock = app.buttons["Dock Beside Chat"].firstMatch
        XCTAssertTrue(dock.waitForExistence(timeout: 5), "no Dock Beside Chat in full screen")
        settle(dock)
        attach("desk-full-screen")
        let kept = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Draft kept'"))
        XCTAssertTrue(kept.firstMatch.exists,
                      "full screen doesn't say the chat's draft is kept")
        // The chat stays laid out under the desk, and XCUITest still lists it: its tree and its
        // hit test pass over the desk's modal trait and plain background (the desk's own hidden
        // Close Inspector shortcut is listed too). What keeps VoiceOver off the chat is the desk
        // being one modal element.
        XCTAssertTrue(app.alerts.firstMatch.exists, "the full-screen desk isn't modal")

        dock.tap()
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "docking didn't bring the desk back beside the chat")
        settle(bar)
        attach("desk-docked-again")
        XCTAssertTrue(wide.isSelected, "docking forgot Wide Desk")
        XCTAssertTrue(source.exists, "docking lost the source turn card")
        let draft = app.textViews.matching(NSPredicate(format: "value BEGINSWITH 'Keep the old flag'")).firstMatch
        XCTAssertTrue(draft.exists, "the chat's draft didn't survive the moves")
        balanced.tap()
        settle(bar)
        XCTAssertTrue(balanced.isSelected, "50 / 50 isn't selected again")
    }

    /// Portrait: no desk controls, one sheet, and a waiting approval named once in it while its
    /// card stays the one place to answer it.
    @MainActor
    func testPortraitCollapsesToOneSheetWithOneDecisionNotice() throws {
        // In portrait a Changes row opens its own sheet, so a file opens the Inspector's sheet
        // (the collapsed desk). The approval is a follow-up sent after the edits turn: a message
        // sent here at launch would go before it.
        let app = launch(["-HERMES_SEND", "many edits",
                          "-HERMES_INSPECTOR_FILE", "README.md", "-HERMES_INSPECTOR_FILE_AFTER", "25",
                          "-HERMES_FOLLOWUP", "approve", "-HERMES_FOLLOWUP_AFTER", "12",
                          "-HERMES_FOLLOWUP_MODE", "sendNext", "-HERMES_FOLLOWUP_SEND", "YES"])
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30), "no window")
        try XCTSkipIf(window.frame.width < 700 || window.frame.width > window.frame.height,
                      "not an iPad in portrait")

        let notice = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH '1 decision waits in the chat'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 90), "no decision notice in the collapsed sheet")
        settle(notice)
        attach("desk-portrait-collapsed")
        XCTAssertFalse(app.descendants(matching: .any)["Inspector width"].exists, "desk controls in portrait")
        // The banner's words as VoiceOver reads them, title and what to do: XCUITest lists the
        // title again inside the combined element.
        let notices = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH '1 decision waits in the chat' AND label CONTAINS 'Answer it'"))
        XCTAssertEqual(notices.count, 1, "the decision is named more than once: \(describe(notices))")
    }

    // MARK: Helpers

    @MainActor
    private func turnToLandscape(_ app: XCUIApplication) throws {
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30), "no window")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let turned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { window.frame.width > window.frame.height }
        }, object: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [turned], timeout: 10), .completed, "the window didn't turn")
        // A phone turned sideways is wide but compact, and the iPhone Duo keeps the Mac's widths.
        try XCTSkipIf(window.frame.height < 700, "not an iPad in landscape")
    }

    /// Waits until the element can be tapped and its frame holds still between two checks, so a
    /// move between widths has finished before the test reads its geometry. A busy chat makes each
    /// accessibility read take seconds, and settling needs two of them.
    @MainActor
    private func settle(_ element: XCUIElement, timeout: TimeInterval = 30) {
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

    /// Each match's type and frame, so a failure says what was found where.
    @MainActor
    private func describe(_ query: XCUIElementQuery) -> String {
        query.allElementsBoundByIndex
            .map { "\($0.elementType.rawValue) \($0.frame)" }
            .joined(separator: "; ")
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
        let bundle = Bundle(for: ReviewDeskUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2", "-HERMES_PUSH_STATE", "authorized",
        ] + arguments
        app.launch()
        // The ask to install the app's plugin, on a fresh install.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }
        return app
    }
}
