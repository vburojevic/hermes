import XCTest

/// The request card above the composer is never wider than the screen (`docs/quick-actions.md` §1):
/// a two-question clarify whose first answer is long, answered, then "Question 2 of 2" checked
/// element by element against the window. The answer's one-line summary, laid out at its own
/// width, once made the whole bottom bar wider than the screen, clipped on both sides. Start the
/// mock first: `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`.
/// Run it on the smallest iPhone, a large one and an iPad.
final class RequestCardUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testALongAnswerKeepsTheNextQuestionOnScreen() async throws {
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        try expectOnScreen(app, "question 1")

        let pick = choice(app, "Yes—Gmail")
        XCTAssertTrue(pick.waitForExistence(timeout: 5), "no long pick")
        pick.tap()
        app.buttons["Next"].tap()
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 2 of 2'").waitForExistence(timeout: 10), "didn't move to question 2")
        // The card moves in with a blur; measure where it settles.
        try await Task.sleep(for: .seconds(1))
        try expectOnScreen(app, "question 2")
        let card = app.descendants(matching: .any)["requestCard"]
        XCTAssertTrue(card.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Which Google Workspace'")).firstMatch.exists, "no summary of the first answer")

        // Answered, the card goes.
        choice(app, "No or not sure").tap()
        app.buttons["Send"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForNonExistence(timeout: 10), "the card stayed")
    }

    /// The answers stay next to the questions, once (`docs/quick-actions.md` §1): after the turn,
    /// and after a relaunch reads the chat back from what Hermes stored. The chat keeps the same
    /// answers from earlier runs, so this looks only below the newest message, the turn it sent.
    @MainActor
    func testAnswersStayNextToTheQuestionsAfterARelaunch() async throws {
        var app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        let answered = { (label: String) in label.contains("You picked Yes—Gmail") && label.contains("You picked No or not sure") }
        choice(app, "Yes—Gmail").tap()
        app.buttons["Next"].tap()
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 2 of 2'").waitForExistence(timeout: 10), "didn't move to question 2")
        choice(app, "No or not sure").tap()
        app.buttons["Send"].tap()

        try expectOneItemInTheNewestTurn(app, holding: answered, timeout: 20, "after the turn")

        app.terminate()
        app = try await launch(["-HERMES_OPEN", "bot:researcher"])
        try expectOneItemInTheNewestTurn(app, holding: answered, timeout: 30, "after a relaunch")
    }

    /// The answered questions in landscape, the iPad's other orientation (`docs/quick-actions.md`
    /// §1): the settled item stays inside the window, with a screenshot to look at.
    @MainActor
    func testAnswersStayInsideTheWindowInLandscape() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "landscape is checked on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        try expectOnScreen(app, "landscape question 1")
        choice(app, "Yes—Gmail").tap()
        app.buttons["Next"].tap()
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 2 of 2'").waitForExistence(timeout: 10), "didn't move to question 2")
        choice(app, "No or not sure").tap()
        app.buttons["Send"].tap()

        // Earlier tests leave answered turns in the same chat: measure the newest one.
        try expectOneItemInTheNewestTurn(app, holding: { $0.contains("asked 2 questions") && $0.contains("You picked No or not sure") },
                                         timeout: 20, "after the turn")
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "settled-questions-landscape"
        attachment.lifetime = .keepAlways
        add(attachment)
        let window = app.windows.firstMatch.frame.insetBy(dx: -0.5, dy: -0.5)
        XCTAssertGreaterThan(window.width, window.height, "the window isn't in landscape (\(window))")
        let settled = itemsInTheNewestTurn(app)
        XCTAssertEqual(settled.count, 1, "not one answered item in the newest turn: \(settled.map(\.label))")
        let frame = try XCTUnwrap(settled.first).frame
        XCTAssertTrue(window.contains(frame), "the answers are \(frame), the window \(window)")
    }

    /// The composer answers each step of the card in landscape, the iPad's other orientation
    /// (`docs/quick-actions.md` §1 and §7): Send reads "Send answer", saves step 1 and moves the card
    /// to step 2, and the last step sends both answers. Screenshots to look at.
    @MainActor
    func testTheComposerAnswersEachStepInLandscape() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "landscape is checked on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, window.height, "the window isn't in landscape (\(window))")

        try type(app, "Somewhere near the river")
        let send = app.buttons["Send answer"]
        XCTAssertTrue(send.waitForExistence(timeout: 5), "Send doesn't answer the step")
        keep("composer-answer-landscape-step-1")
        send.tap()
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 2 of 2'").waitForExistence(timeout: 10), "the composer didn't save step 1")
        // A wide window keeps the whole card up while typing (`RequestDock.docks`), so the saved
        // step shows on the card itself rather than as the dock's "Answer saved.".
        let saved = element(app, "label BEGINSWITH 'Answered, ' AND label ENDSWITH ': Somewhere near the river'")
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the card doesn't keep step 1's answer")
        try await Task.sleep(for: .seconds(1))
        keep("composer-answer-landscape-step-2")
        // Under the keyboard the card scrolls in the room above the composer: its foot stays in the window.
        let card = app.descendants(matching: .any)["requestCard"]
        XCTAssertTrue(card.frame.maxY <= window.maxY + 0.5 && window.intersects(card.frame), "the card is \(card.frame), the window \(window)")

        try type(app, "Under 150")
        XCTAssertTrue(send.waitForExistence(timeout: 5), "Send doesn't answer the last step")
        send.tap()
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForNonExistence(timeout: 10), "the card stayed")
        try expectOneItemInTheNewestTurn(app, holding: { $0.contains("Somewhere near the river") && $0.contains("Under 150") },
                                         timeout: 20, "after the composer answered")
        keep("composer-answer-landscape-answered")
    }

    /// A secret is answered only on its card (`docs/quick-actions.md` §7): in landscape, words in the
    /// composer show the strip that says they go as a message, read as two sentences, inside the
    /// window, and Send doesn't answer.
    @MainActor
    func testASecretAskSaysTheWordsGoAsAMessageInLandscape() async throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "landscape is checked on iPad")
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        // Secrets are asked in a Hermes chat over the backend socket.
        let app = try await launch(["-HERMES_SEND", "secret please"])
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForExistence(timeout: 60), "no secret card")
        let strip = element(app, "label == 'Sends as a message. Answer on the card.'")
        XCTAssertFalse(strip.exists, "the strip shows before anything is typed")
        try type(app, "Which key is this?")
        XCTAssertTrue(strip.waitForExistence(timeout: 5), "no strip saying the words go as a message")
        let window = app.windows.firstMatch.frame.insetBy(dx: -0.5, dy: -0.5)
        XCTAssertGreaterThan(window.width, window.height, "the window isn't in landscape (\(window))")
        XCTAssertTrue(window.contains(strip.frame), "the strip is \(strip.frame), the window \(window)")
        XCTAssertFalse(app.buttons["Send answer"].exists, "Send would answer a secret from the composer")
        keep("composer-secret-landscape")
    }

    /// Answered on another device (`docs/quick-actions.md` §1): Hermes tells no one else, so this
    /// device finds out as the chat moves on and takes the card down. "Answered on another device"
    /// takes its place, then gives way to the answer Hermes stored: one answer, never two.
    @MainActor
    func testACardAnsweredElsewhereGoes() async throws {
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        try await answerElsewhere("clarify")
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForNonExistence(timeout: 10), "the card stayed")
        try expectOneItemInTheNewestTurn(app, holding: { $0.contains("You picked") }, timeout: 30, "once read back")
        XCTAssertFalse(element(app, "label CONTAINS 'Answered on another device'").exists, "the receipt stayed next to the stored answer")
    }

    /// Answered on another device while Hermes is still saving the turn (`docs/chat.md` §2): the
    /// turn ends before any of it is stored ("held save" in the mock, as a busy database does), so
    /// the chat keeps it on screen and reads the chat again until the stored copy is whole. The
    /// answer stays under its question at every read, then gives way to the stored one.
    @MainActor
    func testAnAnswerStaysWhileHermesIsStillSaving() async throws {
        let message = "clarify pair held save"
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", message, "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        try await answerElsewhere("clarify")
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForNonExistence(timeout: 10), "the card stayed")
        // The mock writes the turn 10 s after it ends: look every few seconds through that time.
        // Until then the answer is the one made here; once saved, the stored one.
        let answered = { (label: String) in label.contains("Answered on another device") || label.contains("You picked") }
        for look in 1...6 {
            try expectOneItemInTheNewestTurn(app, message: message, holding: answered, timeout: 4, "at look \(look)")
            try await Task.sleep(for: .seconds(3))
        }
        try expectOneItemInTheNewestTurn(app, message: message, holding: { $0.contains("You picked") }, timeout: 20, "once saved")
        XCTAssertFalse(element(app, "label CONTAINS 'Answered on another device'").exists, "the receipt stayed next to the stored answer")
    }

    /// Away while another device answered: coming back, the card is gone.
    @MainActor
    func testACardAnsweredWhileAwayIsGoneOnReturn() async throws {
        let app = try await launch(["-HERMES_OPEN", "bot:researcher", "-HERMES_SEND_HERE", "clarify pair", "-HERMES_SEND_HERE_AFTER", "4"])
        XCTAssertTrue(element(app, "label BEGINSWITH 'Question 1 of 2'").waitForExistence(timeout: 60), "no clarify card")
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(20))
        try await answerElsewhere("clarify")
        try await Task.sleep(for: .seconds(3))
        app.activate()
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForNonExistence(timeout: 15), "the card was still there on return")
    }

    // MARK: Helpers

    /// Types `text` into the composer.
    @MainActor
    private func type(_ app: XCUIApplication, _ text: String) throws {
        // The chat can still be loading at large text sizes, so this waits for either kind of field
        // before it picks one.
        let field = app.textViews.firstMatch
        _ = field.waitForExistence(timeout: 20)
        let composer = field.exists ? field : app.textFields.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5), "no composer")
        composer.tap()
        // On iPad the first tap can land while the chat is still settling and leave the composer
        // unfocused; keys typed then lose their first letters.
        let keyboard = app.keyboards.firstMatch
        if !keyboard.waitForExistence(timeout: 3) { composer.tap() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), "the composer never took the keyboard")
        composer.typeText(text)
    }

    /// Sends what's typed, once more if the first tap landed while the keyboard was still moving.
    @MainActor
    private func send(_ app: XCUIApplication) {
        let composer = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        app.buttons["Send"].tap()
        // One look after a pause rather than a polled predicate: at large text sizes a streaming
        // chat makes each look slow enough for XCTest to give up on a polled one.
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "sent")], timeout: 3)
        if let text = composer.value as? String, !text.isEmpty, app.buttons["Send"].exists { app.buttons["Send"].tap() }
    }

    /// A screenshot kept with the result.
    @MainActor
    private func keep(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Keeps the accessibility tree beside the screenshot, so VoiceOver's labels can be checked too.
    @MainActor
    private func keepTree(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(string: app.debugDescription)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// Scrolls the Bots list until `element` is on screen. At accessibility text sizes the
    /// filter heading fills the screen and the list hasn't made the rows below it yet; once the
    /// list has scrolled, the heading is gone and a row can sit above the screen instead.
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: 10), element.isHittable { return true }
        let rowList = app.collectionViews.containing(.button, identifier: "needsYou.expand").firstMatch
        let list = rowList.exists ? rowList : app.collectionViews.containing(.any, identifier: "inbox.filter.summary").firstMatch
        guard list.exists else { return false }
        for _ in 0..<6 where !(element.exists && element.isHittable) {
            if element.exists, element.frame.maxY < list.frame.midY { list.swipeDown() } else { list.swipeUp() }
        }
        return element.waitForExistence(timeout: 5) && element.isHittable
    }

    /// `POST /api/mock/answer-elsewhere`: another device answers the newest open `method`.
    private func answerElsewhere(_ method: String) async throws {
        let status = try await mock("answer-elsewhere", ["method": method])
        XCTAssertEqual(status, 200, "the mock had no open \(method) (restart it after pulling)")
    }

    /// A Needs You row's panel shows the approval without answering it; Allow Once answers it, and
    /// the row says so (`docs/inbox.md` §5a).
    @MainActor
    func testNeedsYouRowAnswersOnlyWhenAllowIsTapped() async throws {
        landscapeOnPad()
        // Ada runs no routines, so nothing else is running in her chat when the message goes.
        let app = try await launch(["-HERMES_OPEN", "bot:writer", "-welcome.checklist.hidden", "YES"], profile: "writer")
        try type(app, "now approve older")
        send(app)
        let ready = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Allow Once,'")).firstMatch.waitForExistence(timeout: 60)
        XCTAssertTrue(ready, "no approval card")
        try showBotsNeedingYou(app)
        keep("needs-you-heading")
        let expand = app.buttons["needsYou.expand"].firstMatch
        XCTAssertTrue(reveal(expand, in: app), "no Needs You row")
        let listed = app.buttons.matching(identifier: "needsYou.expand").count
        XCTAssertFalse(app.buttons["needsYou.allow"].exists)
        expand.tap()
        XCTAssertTrue(reveal(app.buttons["needsYou.allow"], in: app), "no Allow Once in the panel")
        settle()
        keep("needs-you-approval")
        keepTree(app, "needs-you-approval-tree")
        // On iPhone the open row's frame takes in its panel, so a tap at its middle lands on the
        // command; the Bot's name is in the header that folds it.
        let header = expand.staticTexts.firstMatch.exists ? expand.staticTexts.firstMatch : expand
        XCTAssertTrue(reveal(header, in: app), "no Hide Request")
        header.tap()
        // The panel folds with an animation, and at large text sizes the list scrolls as it does.
        XCTAssertTrue(app.buttons["needsYou.allow"].waitForNonExistence(timeout: 5), "the panel stayed open")
        XCTAssertTrue(reveal(expand, in: app), "folding the panel answered the request")
        expand.tap()
        XCTAssertTrue(reveal(app.buttons["needsYou.allow"], in: app), "no Allow Once after reopening")
        app.buttons["needsYou.allow"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["needsYou.answered"].firstMatch.waitForExistence(timeout: 10), "no Allowed once")
        settle()
        keep("needs-you-allowed")
        // Another Bot's request can stay listed, so this waits for one row fewer, not for none.
        let rows = app.buttons.matching(identifier: "needsYou.expand")
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", listed - 1), object: rows)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 20), .completed, "the row stayed under Needs You")
    }

    /// A single question offers its picks in the row, and opening the chat takes the person to the
    /// card for an answer in their own words: Open Chat on iPhone, the row itself in the iPad
    /// sidebar, which has no Open Chat of its own.
    @MainActor
    func testNeedsYouRowOffersPicksAndOpensTheChat() async throws {
        landscapeOnPad()
        let app = try await launch(["-HERMES_OPEN", "bot:ops", "-welcome.checklist.hidden", "YES"], profile: "ops")
        try type(app, "now clarify dose older")
        send(app)
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForExistence(timeout: 60), "no request card")
        try showBotsNeedingYou(app)
        let expand = app.buttons["needsYou.expand"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 20))
        expand.tap()
        XCTAssertTrue(app.buttons["needsYou.choice"].firstMatch.waitForExistence(timeout: 10))
        settle()
        keep("needs-you-question")
        if UIDevice.current.userInterfaceIdiom == .pad {
            XCTAssertFalse(app.buttons["needsYou.openChat"].exists, "the sidebar panel has an Open Chat")
            app.buttons["needsYou.row"].firstMatch.tap()
        } else {
            app.buttons["needsYou.openChat"].firstMatch.tap()
        }
        XCTAssertTrue(app.descendants(matching: .any)["requestCard"].waitForExistence(timeout: 20), "Open Chat didn't show the card")
    }

    /// On iPad the list sits beside the chat in landscape, the layout the row's panel is drawn for.
    @MainActor
    private func landscapeOnPad() {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        XCUIDevice.shared.orientation = .landscapeLeft
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
    }

    /// Lets the panel finish opening before a screenshot.
    @MainActor
    private func settle() {
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settle")], timeout: 1)
    }

    /// Back to the Bots list, filtered to Needs You. On iPad the keyboard is put away first, so the
    /// list isn't half hidden behind it.
    @MainActor
    private func showBotsNeedingYou(_ app: XCUIApplication) throws {
        let hide = app.keyboards.buttons["Hide keyboard"].firstMatch
        if hide.exists { hide.tap() }
        let bots = app.buttons["Bots"].firstMatch
        if !bots.isHittable {
            let back = app.navigationBars.buttons.firstMatch
            XCTAssertTrue(back.waitForExistence(timeout: 10))
            back.tap()
        }
        XCTAssertTrue(bots.waitForExistence(timeout: 20))
        bots.tap()
        app.buttons["inbox.filter"].firstMatch.tap()
        let needsYou = app.buttons.matching(NSPredicate(format: "label == 'Needs You' OR label BEGINSWITH 'Needs You,'")).firstMatch
        XCTAssertTrue(needsYou.waitForExistence(timeout: 5), "no Needs You in the filter")
        needsYou.tap()
    }

    /// `POST /api/mock/<path>` on the mock backend, with the dashboard's session token; its status.
    private func mock(_ path: String, _ body: [String: String]) async throws -> Int? {
        let backend = URL(string: (Bundle(for: RequestCardUITests.self).object(forInfoDictionaryKey: "HermesMockBackend") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? "http://127.0.0.1:19119")!
        let (page, _) = try await URLSession.shared.data(from: backend)
        let html = String(decoding: page, as: UTF8.self)
        guard let start = html.range(of: "__HERMES_SESSION_TOKEN__=\"")?.upperBound,
              let end = html[start...].firstIndex(of: "\"") else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: backend.appending(path: "api/mock/\(path)"))
        request.httpMethod = "POST"
        request.setValue(String(html[start..<end]), forHTTPHeaderField: "X-Hermes-Session-Token")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }

    /// Every part of the card, and the composer under it, inside the window (half a point's grace
    /// for rounding), with a screenshot to look at.
    @MainActor
    private func expectOnScreen(_ app: XCUIApplication, _ name: String) throws {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "request-card-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)

        let window = app.windows.firstMatch.frame.insetBy(dx: -0.5, dy: -0.5)
        let card = app.descendants(matching: .any)["requestCard"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "no request card")
        XCTAssertTrue(window.contains(card.frame), "the card is \(card.frame), the window \(window)")
        var outside: [String] = []
        func walk(_ node: any XCUIElementSnapshot) {
            if !node.frame.isEmpty, !window.contains(node.frame) {
                outside.append("\(node.label.isEmpty ? node.identifier : node.label) at \(node.frame)")
            }
            node.children.forEach(walk)
        }
        walk(try card.snapshot())
        XCTAssertEqual(outside, [], "past the window's edges (\(window))")

        let composer = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(composer.exists, "no composer")
        XCTAssertTrue(window.contains(composer.frame), "the composer is \(composer.frame), the window \(window)")
    }

    /// Launched with Research Buddy quiet: a turn an earlier test left running in its chat would make
    /// this one's message a redirect (Hermes's default busy mode), so it's stopped first.
    @MainActor
    private func launch(_ arguments: [String], profile: String = "researcher") async throws -> XCUIApplication {
        let stopped = try await mock("stop-turns", ["profile": profile])
        XCTAssertEqual(stopped, 200, "the Bot's turn didn't stop (restart the mock after pulling)")
        let bundle = Bundle(for: RequestCardUITests.self)
        func setting(_ key: String, _ fallback: String) -> String {
            (bundle.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        }
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", setting("HermesMockGateway", "http://127.0.0.1:18642"),
            "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", setting("HermesMockBackend", "http://127.0.0.1:19119"),
            "-HERMES_RESET_INBOX", "YES", "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
            // One message, and no notifications ask over the chat.
            "-HERMES_SEND_HERE_ROUNDS", "1", "-push.primeDeclines", "2",
        ] + arguments
        app.launch()
        return app
    }

    /// Exactly one item for Research Buddy's two questions below the newest `message`, the turn
    /// this test sent, and its label passes `holding`. Earlier turns in the chat sit above
    /// that message, and a long chat leaves them out of the accessibility tree, so only the newest
    /// turn is counted.
    @MainActor
    private func expectOneItemInTheNewestTurn(_ app: XCUIApplication, message: String = "clarify pair", holding: @escaping (String) -> Bool,
                                              timeout: TimeInterval, _ when: String) throws {
        let one = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let found = self.itemsInTheNewestTurn(app, message: message)
            return found.count == 1 && holding(found[0].label)
        }, object: nil)
        if XCTWaiter().wait(for: [one], timeout: timeout) != .completed {
            XCTFail("not one answered item in the newest turn \(when): \(itemsInTheNewestTurn(app, message: message).map(\.label))")
        }
    }

    /// The items for Research Buddy's two questions below the newest `message`, with their frames.
    @MainActor
    private func itemsInTheNewestTurn(_ app: XCUIApplication, message: String = "clarify pair") -> [(label: String, frame: CGRect)] {
        guard let tree = try? app.snapshot() else { return [] }
        var messages: [CGRect] = [], items: [(label: String, frame: CGRect)] = []
        func walk(_ node: any XCUIElementSnapshot) {
            if node.label == "You: \(message)" { messages.append(node.frame) }
            // The whole item, not its "… asked 2 questions" caption.
            if node.elementType == .other, node.label.hasPrefix("Research Buddy asked 2 questions.") {
                items.append((node.label, node.frame))
            }
            node.children.forEach(walk)
        }
        walk(tree)
        guard let newest = messages.max(by: { $0.minY < $1.minY }) else { return [] }
        return items.filter { $0.frame.minY >= newest.maxY }
    }

    /// A choice on the request card: answered questions earlier in the chat show the same words.
    @MainActor
    private func choice(_ app: XCUIApplication, _ prefix: String) -> XCUIElement {
        app.descendants(matching: .any)["requestCard"].buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    @MainActor
    private func element(_ app: XCUIApplication, _ format: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: format)).firstMatch
    }
}
