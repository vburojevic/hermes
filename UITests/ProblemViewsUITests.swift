import XCTest

/// The error views (`docs/errors.md` §2) from the Debug gallery (`-HERMES_PROBLEM`): every size
/// in landscape, light and dark, attached as `landscape-<size>-<look>`; and Command-C, which
/// copies only the details' domain and code here and on the Mac. Return runs Check Again on the
/// Mac only: iPadOS fires a default action only in alerts and sheets. Run on an iPad simulator;
/// needs no mock.
final class ProblemViewsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testEverySizeInLandscape() throws {
        try XCTSkipIf(UIDevice.current.userInterfaceIdiom != .pad, "landscape is checked on iPad")
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .landscapeLeft
        for look in ["light", "dark"] {
            for size in ["card", "screen", "banner", "row", "toast"] {
                let app = launch(size, look: look)
                // The toast page has no other text, so its message is what shows it opened.
                let shown = size == "toast"
                    ? app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Back online'")).firstMatch
                    : app.staticTexts.firstMatch
                XCTAssertTrue(shown.waitForExistence(timeout: 20), "\(size) didn't open")
                // The toast slides in and the look settles after the first window.
                Thread.sleep(forTimeInterval: 2)
                let window = app.windows.firstMatch.frame
                XCTAssertGreaterThan(window.width, window.height, "\(size) \(look) isn't in landscape")
                attach("landscape-\(size)-\(look)")
                app.terminate()
            }
        }
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testCommandCCopiesOnlyTheDetails() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = launch("card:conn.refused", look: "light")
        XCTAssertTrue(app.buttons["Details"].waitForExistence(timeout: 20), "no Details")

        // Command-C copies the details only while they're open.
        UIPasteboard.general.string = "before"
        app.buttons["Details"].tap()
        let detail = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'NSURLErrorDomain'")).firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 5), "Details didn't open")
        attach("keys-details-open")
        app.typeKey("c", modifierFlags: .command)
        Thread.sleep(forTimeInterval: 1)
        // iOS won't let the test runner read what another app copied, so the run's script reads
        // the simulator's pasteboard from the Mac and checks it against this label.
        let note = XCTAttachment(string: detail.label)
        note.name = "keys-details-label"
        note.lifetime = .keepAlways
        add(note)
    }

    // MARK: Helpers

    @MainActor
    private func launch(_ page: String, look: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_PROBLEM", page, "-HERMES_GALLERY_LOOK", look,
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO",
        ]
        app.launch()
        return app
    }

    @MainActor
    private func attach(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
