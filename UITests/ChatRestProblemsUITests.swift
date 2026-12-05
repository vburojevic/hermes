import XCTest

/// The rest of a chat's errors (`docs/errors.md` §8.4, §8.5) against the mock with Bot Mode, asking
/// with events (`python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642
/// --prompt-shape events`), each attached as a screenshot named after its case: an answer to an
/// approval that didn't reach Hermes (the socket is cut before `approval.respond` runs, `POST
/// /api/mock/lose-answer`), a note that didn't reach a helper ("drop" in the note), Stop on a helper
/// that had already finished, and background processes that didn't start or were lost (`POST
/// /api/mock/processes/exit`). On iPad they're taken in landscape.
/// Elsewhere: pass `HERMES_MOCK_GATEWAY=…` and `HERMES_MOCK_BACKEND=…` to xcodebuild.
final class ChatRestProblemsUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    /// The answer goes only once Hermes has it: here it doesn't, so the card comes back and says why.
    @MainActor
    func testAnAnswerThatDidntReachHermes() async throws {
        let app = launch(["-HERMES_SEND", "Please approve this command"])
        let allow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow Once'")).firstMatch
        XCTAssertTrue(allow.waitForExistence(timeout: 60), "no approval card")
        try await Self.postBackend("api/mock/lose-answer", ["method": "approval.respond", "taken": false])
        allow.tap()
        try show(app, "answer-not-delivered", containing: "didn't get your answer")
    }

    /// A note the gateway broke on is a failure with Try Again, never "it finished".
    @MainActor
    func testANoteThatDidntReachAHelper() throws {
        let app = launch(["-HERMES_SEND", "Run the helpers slowly",
                          "-HERMES_HELPERS", "steer:1", "-HERMES_HELPERS_AFTER", "12",
                          "-HERMES_HELPERS_NOTE", "Also check the drop handler"])
        try show(app, "helper-note-not-sent", containing: "didn't reach helper 1")
    }

    /// Stop on a helper that had already finished says so in its title and message.
    @MainActor
    func testStoppingAHelperThatHadFinished() throws {
        let app = launch(["-HERMES_SEND", "Run the helpers slowly",
                          "-HERMES_HELPERS", "stop:2", "-HERMES_HELPERS_AFTER", "25"])
        try show(app, "helper-stop-finished", containing: "Couldn't stop helper 2")
    }

    /// A process that never ran says so in the chip, and the Terminal tells it apart from one the
    /// gateway lost in a restart (§8.5 process.failed).
    @MainActor
    func testProcessesThatDidntStartOrWereLost() async throws {
        try await Self.postBackend("api/mock/processes/reset", [:])
        let app = launch(["-HERMES_SEND", "Start the processes"])
        let chip = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'background processes running'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 60), "no process chip")
        try await Self.endProcess("make release", reason: "failed_start")
        try show(app, "process-didnt-start", containing: "Release build didn't start")
        try await Self.endProcess("docs:dev", reason: "lost")
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'processes failed'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 60), "no failed chip")
        failed.tap()
        try show(app, "process-lost", containing: "Lost when")
    }

    // MARK: Helpers

    private static var backend: URL {
        let bundle = Bundle(for: ChatRestProblemsUITests.self)
        let value = (bundle.object(forInfoDictionaryKey: "HermesMockBackend") as? String).flatMap { $0.isEmpty ? nil : $0 }
        return URL(string: value ?? "http://127.0.0.1:19119")!
    }

    /// The dashboard's session token, as its page hands it to the app (ungated mock).
    private static func token() async throws -> String {
        let (data, _) = try await URLSession.shared.data(from: backend)
        let page = String(decoding: data, as: UTF8.self)
        guard let start = page.range(of: "__HERMES_SESSION_TOKEN__=\"")?.upperBound,
              let end = page[start...].firstIndex(of: "\"") else { throw URLError(.userAuthenticationRequired) }
        return String(page[start..<end])
    }

    /// Posts to one of the backend's mock switches, which need the dashboard's token.
    private static func postBackend(_ path: String, _ body: [String: Any]) async throws {
        var request = URLRequest(url: backend.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(try await token(), forHTTPHeaderField: "X-Hermes-Session-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "\(path) refused")
    }

    /// Ends a mock process (by a word of its command) with no event, as Hermes's registry does.
    private static func endProcess(_ word: String, reason: String) async throws {
        try await postBackend("api/mock/processes/exit", ["process": word, "code": 1, "reason": reason])
    }

    @MainActor
    private func launch(_ flags: [String]) -> XCUIApplication {
        let bundle = Bundle(for: ChatRestProblemsUITests.self)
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
        let found = shown.waitForExistence(timeout: 60)
        Thread.sleep(forTimeInterval: 1.5)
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
