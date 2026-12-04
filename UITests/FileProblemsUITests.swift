import XCTest

/// Files that can't be read say why (`docs/errors.md` §10.2, §10.3), against the mock. Start it
/// first: `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`. Elsewhere:
/// pass `HERMES_MOCK_GATEWAY=…` and `HERMES_MOCK_BACKEND=…` to xcodebuild (they go in the test
/// bundle's Info.plist). Each test attaches its screens as `<device>-<what>`; on iPad they run in
/// landscape.
final class FileProblemsUITests: XCTestCase {
    private let mock = FileProblemsMock()

    override func setUp() {
        // Each screen is attached before its checks, so a run on a build without these cards
        // (the before shots) still records every screen.
        continueAfterFailure = true
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    /// "unreadable": the reply's picture isn't there (a 404, the note in its place), and its link
    /// to the project's `config.yaml` opens in the Inspector, where Hermes's 403 reads as a card.
    @MainActor
    func testAFileHermesKeepsPrivateSaysWhy() {
        let app = launch("-HERMES_OPEN", "chat:20261013_141500_site01",
                         "-HERMES_SEND_HERE", "unreadable", "-HERMES_SEND_HERE_AFTER", "6", "-HERMES_SEND_HERE_ROUNDS", "1")
        // iPad's accessibility tree can list the link twice; either one opens the file.
        let link = app.links["the config file"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 60), "the reply didn't arrive")
        let note = element(in: app, contains: "This picture is gone")
        _ = note.waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 1)
        attach("chat")
        XCTAssertTrue(note.exists, "no note for the missing picture")

        link.tap()
        let card = element(in: app, beginsWith: "Couldn't open this file")
        _ = card.waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 2)
        attach("inspector")
        XCTAssertTrue(card.exists, "the Inspector didn't say why")
        XCTAssertTrue(element(in: app, contains: "Hermes keeps this file private.").exists, "the card doesn't give the cause")
    }

    /// "widget media refused": a picture that's gone opens to its card in the viewer.
    @MainActor
    func testAGonePictureSaysSoInTheViewer() {
        let app = launch("-HERMES_SEND", "widget media refused")
        let tile = element(in: app, beginsWith: "The old homepage hero")
        XCTAssertTrue(tile.waitForExistence(timeout: 60), "no grid")
        tile.tap()
        let gone = element(in: app, beginsWith: "This picture is gone")
        _ = gone.waitForExistence(timeout: 20)
        Thread.sleep(forTimeInterval: 1)
        attach("viewer-gone")
        XCTAssertTrue(gone.exists, "the viewer didn't say why")
    }

    /// Save with Photos turned off: the alert with the way to turn it on, and its Setup page.
    @MainActor
    func testPhotosOffSaysHowToTurnItOn() {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .photos)
        let launched = launch("-HERMES_SEND", "widget gateway image")
        let tile = element(in: launched, beginsWith: "A diagram of the launch flow")
        XCTAssertTrue(tile.waitForExistence(timeout: 60), "no picture")
        tile.tap()
        let save = launched.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 20), "no Save in the viewer")
        save.tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let deny = springboard.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Don'")).firstMatch
        if deny.waitForExistence(timeout: 10) { deny.tap() }
        XCTAssertTrue(launched.alerts["Photos is off for Hermes"].waitForExistence(timeout: 10), "no Photos alert")
        Thread.sleep(forTimeInterval: 1)
        attach("photos-off")
        launched.terminate()

        let setup = launch("-HERMES_OPEN", "settings", "-HERMES_SETTINGS_SETUP", "device.photos")
        XCTAssertTrue(element(in: setup, contains: "Photos").waitForExistence(timeout: 20), "no Photos setup page")
        Thread.sleep(forTimeInterval: 2)
        attach("photos-setup")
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
private struct FileProblemsMock {
    let gateway: URL
    let backend: URL
    let key = "dev-key-0123456789abcdef"

    init() {
        let bundle = Bundle(for: FileProblemsUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        gateway = URL(string: setting("HermesMockGateway", "http://127.0.0.1:18642"))!
        backend = URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119"))!
    }
}
