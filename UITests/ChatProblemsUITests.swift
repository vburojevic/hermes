import XCTest

/// A chat's errors (`docs/errors.md` §8, §10) against the mock with Bot Mode
/// (`python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`), each attached as a
/// screenshot named after its case: a failed run ("fail" in the message), Hermes refusing a message
/// (`POST /api/mock/owner {"mode": "unknown-reason", "profile": "default", "seconds": 600}` first)
/// and a refused file (a name with "refuseupload"). On iPad they're taken in landscape. Elsewhere:
/// pass `HERMES_MOCK_GATEWAY=…` and `HERMES_MOCK_BACKEND=…` to xcodebuild.
final class ChatProblemsUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    /// The run fails with the provider's words: the reply says so once, with Try Again.
    @MainActor
    func testAFailedRun() throws {
        let app = launch(["-HERMES_OPEN", "bot:default", "-HERMES_SEND", "Please fail this one"])
        try show(app, "failed-run", containing: "overloaded")
    }

    /// Hermes refuses the message for a reason newer than the app: its own words, never red.
    @MainActor
    func testAHermesRefusal() throws {
        let app = launch(["-HERMES_OPEN", "bot:default", "-HERMES_SEND", "Hello there", "-HERMES_SEND_AFTER", "6"])
        try show(app, "refusal", containing: "maintenance")
    }

    /// Hermes can't save the file: the reason in plain words, and the message and file stay.
    @MainActor
    func testARefusedFile() throws {
        let file = URL(filePath: NSTemporaryDirectory()).appending(path: "notes-refuseupload.csv")
        try Data("name,count\nhermes,1\n".utf8).write(to: file)
        let app = launch(["-HERMES_ATTACH", file.path, "-HERMES_SEND", "Here are the notes"])
        try show(app, "refused-file", containing: "disk space")
    }

    // MARK: Helpers

    @MainActor
    private func launch(_ flags: [String]) -> XCUIApplication {
        let bundle = Bundle(for: ChatProblemsUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2", "-welcome.checklist.hidden", "YES",
        ] + flags
        app.launch()
        return app
    }

    /// Waits for the error's words, lets the row settle, checks the iPad is in landscape and
    /// attaches the screen.
    @MainActor
    private func show(_ app: XCUIApplication, _ name: String, containing words: String) throws {
        let shown = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", words, words)).firstMatch
        let found = shown.waitForExistence(timeout: 45)
        Thread.sleep(forTimeInterval: 2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(found, "\(name): no “\(words)” on screen")
        if UIDevice.current.userInterfaceIdiom == .pad {
            let window = app.windows.firstMatch.frame
            XCTAssertGreaterThan(window.width, window.height, "\(name) isn't in landscape")
        }
    }
}
