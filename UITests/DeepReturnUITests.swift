import UIKit
import XCTest

/// From a turn to its Board card or checkpoint and back (`docs/checkpoints.md` §2.1).
/// Start the mock first, with its fixed ids:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642 --deep-return`.
final class DeepReturnUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try await scenario("linked")
    }

    /// Open on the turn's card row shows the card with Back to Turn 4, which returns to the turn.
    @MainActor
    func testACardOpensAndReturnsToItsTurn() throws {
        let app = launch(chat: "dr_linked_turn", state: "changes")
        let open = app.buttons["deepReturn.board"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 40), "no Board card row above the turn's files")
        attach("changes")
        open.tap()

        let back = app.buttons["deepReturn.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 15), "no Back to Turn on the Board card")
        XCTAssertEqual(back.label, "Back to Turn 4")
        attach("board")
        back.tap()

        let chain = app.descendants(matching: .any)["deepReturn.chain"].firstMatch
        XCTAssertTrue(chain.waitForExistence(timeout: 10), "the turn's links aren't in the chat after coming back")
        XCTAssertTrue(chain.isHittable || back.isHittable, "the turn came back off screen")
        attach("returned")
    }

    /// The way back leaves the project's screens in order: the same card opens again, more than
    /// once, and each time leads back to the turn.
    @MainActor
    func testACardOpensAgainAfterComingBack() throws {
        let app = launch(chat: "dr_linked_turn", state: "changes")
        for round in 1...3 {
            let open = app.buttons["deepReturn.board"].firstMatch
            XCTAssertTrue(open.waitForExistence(timeout: 40), "no Board card row, round \(round)")
            open.tap()
            let back = app.buttons["deepReturn.back"].firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 15), "no Back to Turn on the Board card, round \(round)")
            back.tap()
            let changes = app.buttons["outcomeFileChangesRow"].firstMatch
            XCTAssertTrue(changes.waitForExistence(timeout: 10), "the chat didn't come back, round \(round)")
            attach("returned \(round)")
            if round < 3 { changes.tap() }
        }
    }

    /// The return lands where the chat was scrolled to, and stays there. The turn's own reply is
    /// what's measured: Back to Turn 4 comes in above it and pushes only what's before the turn up.
    /// Not the files row, whose button reports its frame with or without the row's padding.
    @MainActor
    func testTheTurnComesBackWhereItWasAndStays() throws {
        let app = launch(chat: "dr_linked_turn")
        let message = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Fix wake reconnect backoff and add tests")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 40), "the chat didn't open")
        // Off the bottom, so neither the end of the chat nor a centered turn passes for the place.
        let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 90)), withVelocity: .slow, thenHoldForDuration: 0.3)
        RunLoop.current.run(until: .now + 1)
        let changes = app.buttons["outcomeFileChangesRow"].firstMatch
        XCTAssertTrue(changes.waitForExistence(timeout: 5) && changes.isHittable, "the turn's files aren't on screen")
        let reply = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Fixed the wake reconnect backoff")).firstMatch
        XCTAssertTrue(reply.exists, "the turn's reply isn't in the chat")
        attach("left")
        let left = reply.frame.minY
        changes.tap()

        let open = app.buttons["deepReturn.board"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 20), "no Board card row above the turn's files")
        open.tap()
        let back = app.buttons["deepReturn.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 15), "no Back to Turn on the Board card")
        back.tap()

        let chain = app.descendants(matching: .any)["deepReturn.chain"].firstMatch
        XCTAssertTrue(chain.waitForExistence(timeout: 10), "the turn's links aren't in the chat after coming back")
        RunLoop.current.run(until: .now + 1)
        attach("landed")
        let landed = reply.frame.minY
        XCTAssertEqual(landed, left, accuracy: 2, "the turn came back somewhere else")
        RunLoop.current.run(until: .now + 2)
        XCTAssertEqual(reply.frame.minY, landed, accuracy: 1, "the chat moved after landing")
    }

    /// Another Bot's chat in between: back says so and stays, and only Switch goes.
    @MainActor
    func testAnotherBotsChatIsNeverLeftSilently() throws {
        let app = launch(chat: "dr_linked_turn", state: "mismatch")
        let card = app.descendants(matching: .any)["deepReturn.mismatch"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 45), "Back to Turn went without asking")
        attach("mismatch")
        app.buttons["deepReturn.stay"].firstMatch.tap()
        let back = app.buttons["deepReturn.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), "Stay Here didn't keep the card")
        back.tap()
        let change = app.buttons["deepReturn.switch"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        XCTAssertTrue(app.descendants(matching: .any)["deepReturn.chain"].firstMatch.waitForExistence(timeout: 10),
                      "Switch didn't return to the turn")
    }

    /// A deleted card keeps the turn's files.
    @MainActor
    func testADeletedCardKeepsTheTurnsFiles() async throws {
        try await scenario("deleted_card")
        let app = launch(chat: "dr_linked_turn", state: "changes")
        XCTAssertTrue(app.descendants(matching: .any)["deepReturn.edge"].firstMatch.waitForExistence(timeout: 40),
                      "nothing says the card was deleted")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Reconnect.swift'"))
            .firstMatch.exists, "the turn's files went with the card")
        attach("deleted-card")
    }

    /// A turn with no ids has no card or checkpoint, whatever a card's title says.
    @MainActor
    func testATurnWithoutIDsLinksToNothing() throws {
        let app = launch(chat: "dr_no_link_turn", state: "changes")
        XCTAssertTrue(app.descendants(matching: .any)["deepReturn.noLink"].firstMatch.waitForExistence(timeout: 40))
        XCTAssertFalse(app.buttons["deepReturn.board"].exists, "a card was matched by its title")
        XCTAssertFalse(app.buttons["deepReturn.restore"].exists, "a checkpoint was guessed")
        attach("no-link")
    }

    /// Restore… asks, and Cancel leaves everything as it was.
    @MainActor
    func testRestoreAsksFirst() throws {
        let app = launch(chat: "dr_linked_turn", state: "changes")
        let restore = app.buttons["deepReturn.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 40), "no checkpoint row above the turn's files")
        restore.tap()
        let confirm = app.buttons["deepReturn.confirm.restore"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Restore… didn't ask")
        XCTAssertTrue(confirm.isEnabled)
        attach("restore")
        app.buttons["deepReturn.confirm.cancel"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
    }

    /// Restore Files puts the files back and ends on the chat, which keeps its turns. Asking again
    /// from the turn's changes finds nothing left to put back.
    @MainActor
    func testRestoringFilesKeepsTheChatsTurns() throws {
        let app = launch(chat: "dr_linked_turn", state: "changes")
        let restore = app.buttons["deepReturn.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 40), "no checkpoint row above the turn's files")
        restore.tap()
        let confirm = app.buttons["deepReturn.confirm.restore"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Restore… didn't ask")
        wait(for: confirm, enabled: true, timeout: 15, "Restore Files never became available")
        confirm.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 30), "the files weren't restored")
        XCTAssertFalse(app.alerts.firstMatch.exists, "the restore ended in an error")

        // The chat shows one sheet at a time, so the turn's changes closed before Restore… asked.
        let changes = app.buttons["outcomeFileChangesRow"].firstMatch
        XCTAssertTrue(changes.waitForExistence(timeout: 10), "the chat lost the turn's files")
        for _ in 0..<5 where !changes.isHittable { app.swipeDown() }
        changes.tap()
        XCTAssertTrue(restore.waitForExistence(timeout: 20), "the turn lost its checkpoint row")
        restore.tap()
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "the turn lost its checkpoint")
        wait(for: confirm, enabled: false, timeout: 15, "the files still differ from the checkpoint")
        attach("restored")
        app.buttons["deepReturn.confirm.cancel"].firstMatch.tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Fix wake reconnect backoff and add tests'"))
            .firstMatch.exists, "the chat lost the turn")
    }

    /// Nothing is restored under a running turn: the sheet says why and waits.
    @MainActor
    func testRestoreWaitsForTheTurnToEnd() throws {
        let app = launch(chat: "dr_linked_turn", state: "changes",
                         extra: ["-HERMES_SEND_HERE", "slow", "-HERMES_SEND_HERE_AFTER", "15", "-HERMES_SEND_HERE_ROUNDS", "1"])
        let restore = app.buttons["deepReturn.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 40), "no checkpoint row above the turn's files")
        restore.tap()
        let confirm = app.buttons["deepReturn.confirm.restore"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Restore… didn't ask")
        wait(for: confirm, enabled: false, timeout: 40, "Restore Files stayed available while Hermes worked")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Hermes is still working'"))
            .firstMatch.waitForExistence(timeout: 5), "nothing says why Restore Files waits")
        attach("restore-running")
    }

    /// The gateway goes away under the open sheet: Restore Files waits until it is back.
    @MainActor
    func testRestoreWaitsForTheGateway() async throws {
        let app = launch(chat: "dr_linked_turn", state: "changes")
        let restore = app.buttons["deepReturn.restore"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 40), "no checkpoint row above the turn's files")
        restore.tap()
        let confirm = app.buttons["deepReturn.confirm.restore"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "Restore… didn't ask")
        try await scenario("backend_unavailable")
        wait(for: confirm, enabled: false, timeout: 40, "Restore Files stayed available offline")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'is offline'"))
            .firstMatch.waitForExistence(timeout: 5), "nothing says why Restore Files waits")
        attach("restore-offline")
    }

    /// With Bot Mode down the turn keeps its files, and Retry finds its links once it is back.
    @MainActor
    func testRetryFindsTheLinksOnceTheGatewayIsBack() async throws {
        try await scenario("backend_unavailable")
        let app = launch(chat: "dr_linked_turn", state: "changes")
        XCTAssertTrue(app.descendants(matching: .any)["deepReturn.edge"].firstMatch.waitForExistence(timeout: 60),
                      "nothing says the links can't be checked")
        XCTAssertFalse(app.buttons["deepReturn.board"].exists, "an unchecked link is offered")
        let retry = app.buttons["deepReturn.edgeAction"].firstMatch
        XCTAssertTrue(retry.exists, "no Retry")
        attach("backend-unavailable")
        try await scenario("linked")
        // The app may find the gateway back and check again by itself, which takes Retry away.
        let board = app.buttons["deepReturn.board"].firstMatch
        for _ in 0..<12 where !board.waitForExistence(timeout: 5) {
            if retry.exists, retry.isHittable { retry.tap() }
        }
        XCTAssertTrue(board.exists, "Retry didn't find the turn's links")
        attach("retried")
    }

    /// With Reduce Motion on, the way back and its refusal both work, without a glide.
    @MainActor
    func testReturningWithReduceMotion() throws {
        try XCTSkipUnless(UIAccessibility.isReduceMotionEnabled, "Turn on Reduce Motion on the simulator first")
        let app = launch(chat: "dr_linked_turn", state: "mismatch")
        let change = app.buttons["deepReturn.switch"].firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 45), "Back to Turn went without asking")
        attach("reduce-motion-mismatch")
        change.tap()
        let board = app.buttons["deepReturn.board"].firstMatch
        XCTAssertTrue(board.waitForExistence(timeout: 10), "Switch didn't return to the turn")
        board.tap()
        let back = app.buttons["deepReturn.back"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 15), "no Back to Turn on the Board card")
        back.tap()
        XCTAssertTrue(app.descendants(matching: .any)["deepReturn.chain"].firstMatch.waitForExistence(timeout: 10),
                      "the turn's links aren't in the chat after coming back")
        attach("reduce-motion-returned")
    }

    /// The Board, its card and a project's chats are steps of one path, so the ordinary ways back,
    /// the button and the swipe, each leave one of them.
    @MainActor
    func testTheBoardItsCardAndAChatGoBackOneStepAtATime() throws {
        let app = launch(open: "project:p_4f2a9c1e")
        let home = app.buttons["Project actions"].firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 40), "the project's home didn't open")
        try XCTSkipIf(app.frame.width > 500, "Only an iPhone pushes the card over the Board")

        func button(_ words: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }
        let backButton = app.navigationBars.buttons.element(boundBy: 0)

        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Board'")).firstMatch.tap()
        let card = button("Write the App Store listing")
        XCTAssertTrue(card.waitForExistence(timeout: 15), "the Board didn't open on the column that needs you")
        card.tap()
        let cardActions = app.buttons["Card actions"].firstMatch
        XCTAssertTrue(cardActions.waitForExistence(timeout: 10), "the card didn't open")
        attach("card")

        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(cardActions.waitForNonExistence(timeout: 10), "the swipe didn't close the card")
        XCTAssertTrue(card.waitForExistence(timeout: 5) && card.isHittable, "the swipe left the Board too")
        attach("board")

        backButton.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 10), "the back button didn't lead to the project's home")

        button("Swift 6 migration plan").tap()
        XCTAssertTrue(home.waitForNonExistence(timeout: 10), "the project's chat didn't open")
        attach("chat")
        backButton.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 10), "the back button didn't lead from the chat to the project")
        attach("home")
    }

    // MARK: Helpers

    private func setting(_ key: String, _ fallback: String) -> String {
        (Bundle(for: DeepReturnUITests.self).object(forInfoDictionaryKey: key) as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }

    private func scenario(_ name: String) async throws {
        let base = try XCTUnwrap(URL(string: setting("HermesMockBackend", "http://127.0.0.1:19119")))
        var request = URLRequest(url: base.appending(path: "api/mock/deep-return/scenario"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["scenario": name])
        let (_, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, "the mock didn't take \(name)")
    }

    @MainActor
    private func wait(for button: XCUIElement, enabled: Bool, timeout: TimeInterval, _ message: String) {
        let state = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == %@", NSNumber(value: enabled)), object: button)
        XCTAssertEqual(XCTWaiter().wait(for: [state], timeout: timeout), .completed, message)
    }

    @MainActor
    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "deep-return-\(name)"
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor
    private func launch(chat: String, state: String? = nil, extra: [String] = []) -> XCUIApplication {
        launch(open: "chat:\(chat)", state: state, extra: extra)
    }

    @MainActor
    private func launch(open: String, state: String? = nil, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            "-push.primeDeclines", "2", "-HERMES_PUSH_STATE", "authorized",
            "-HERMES_OPEN", open,
        ] + (state.map { ["-HERMES_DEEP_RETURN", $0] } ?? []) + extra
        app.launch()
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 4) { notNow.tap() }
        return app
    }
}
