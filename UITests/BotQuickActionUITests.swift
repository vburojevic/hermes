import XCTest

/// Touch and hold the app's icon on the Home Screen and its menu offers "Message <Bot>" for the
/// connected Bots; choosing one opens that Bot's chat with the composer ready to type
/// (`docs/bots-groups-skills.md` §1.1). Quick actions are iPhone and iPad only. Start the mock
/// first: `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`. Each test
/// attaches its screens as `<device>-<what>`; on iPad they run in landscape.
final class BotQuickActionUITests: XCTestCase {
    @MainActor private var springboard: XCUIApplication {
        XCUIApplication(bundleIdentifier: "com.apple.springboard")
    }
    private let gateway = URL(string: "http://127.0.0.1:18642")!
    private let backend = URL(string: "http://127.0.0.1:19119")!

    override func setUp() async throws {
        continueAfterFailure = false
        await MainActor.run {
            if UIDevice.current.userInterfaceIdiom == .pad { XCUIDevice.shared.orientation = .landscapeLeft }
        }
    }

    override func tearDown() async throws {
        // A failed stale test leaves no Bot missing from the mock.
        _ = try? await post("api/mock/profile-gone", ["profile": "researcher", "gone": false])
        await MainActor.run {
            XCUIDevice.shared.orientation = .portrait
            XCUIDevice.shared.appearance = .light
        }
    }

    /// With the app in the background, each appearance: the menu lists the Bots, and choosing one
    /// opens its chat with the composer focused.
    @MainActor
    func testMessageABotWhileTheAppRuns() throws {
        for (appearance, name) in [(XCUIDevice.Appearance.light, "light"), (.dark, "dark")] {
            XCUIDevice.shared.appearance = appearance
            // Settings → Appearance as stored, so the app follows even if the phone is slow to switch.
            let app = launch("-HERMES_OPEN", "bot:researcher", "-appearance", name)
            XCTAssertTrue(app.buttons["botChatTitle"].waitForExistence(timeout: 60), "the Bot Chat didn't open")
            Thread.sleep(forTimeInterval: 2)
            XCUIDevice.shared.press(.home)

            let item = try quickAction("Message Hermes", "menu-\(name)")
            XCTAssertTrue(springboard.buttons["Message Research Buddy"].exists, "Research Buddy isn't in the menu")
            item.tap()
            try expectBotChat("Hermes", in: app, "warm-\(name)")
            app.terminate()
        }
    }

    /// With the app quit: the shortcut launches it straight into the Bot's chat.
    @MainActor
    func testMessageABotFromAColdLaunch() throws {
        let app = launch("-HERMES_OPEN", "bots")
        Thread.sleep(forTimeInterval: 4)
        app.terminate()

        try quickAction("Message Ada", "menu-cold").tap()
        try expectBotChat("Ada", in: app, "cold")
        app.terminate()
    }

    /// A Bot deleted elsewhere after the menu was made: its shortcut opens nothing, and no other
    /// Bot's chat in its place.
    @MainActor
    func testAShortcutToADeletedBotOpensNothing() async throws {
        let app = launch("-HERMES_OPEN", "bots")
        try await Task.sleep(for: .seconds(4))
        // Going to the Home Screen saves the window on the Bots list, so the stale launch restores
        // that list rather than a chat an earlier test left open.
        XCUIDevice.shared.press(.home)
        try await Task.sleep(for: .seconds(2))
        app.terminate()
        let status = try await post("api/mock/profile-gone", ["profile": "researcher"])
        XCTAssertEqual(status, 200, "the mock didn't take it (restart it after pulling)")

        try quickAction("Message Research Buddy", "menu-stale").tap()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the app didn't open")
        // A launch from the Home Screen carries no test flags, so What's New can cover the screen,
        // and it can arrive late. Wait past the shortcut's 5 second wait for the gateway's list,
        // dismissing What's New whenever it shows.
        let whatsNew = app.buttons["Continue"]
        let deadline = Date.now.addingTimeInterval(12)
        while Date.now < deadline {
            if whatsNew.exists && whatsNew.isHittable { whatsNew.tap() }
            try await Task.sleep(for: .milliseconds(500))
        }
        attach("stale")
        let title = app.buttons["botChatTitle"]
        if title.exists {
            // Once deleted, the Bot's chat would show its profile name rather than its display name.
            XCTAssertFalse(title.label.hasPrefix("Research Buddy") || title.label.hasPrefix("researcher"),
                           "the deleted Bot's chat opened")
        }
        XCTAssertFalse(composerHasFocus(in: app), "a composer took focus for the stale shortcut")
        app.terminate()

        // The next launch republishes the menu without the deleted Bot.
        _ = launch("-HERMES_OPEN", "bots")
        try await Task.sleep(for: .seconds(4))
        XCUIDevice.shared.press(.home)
        _ = try quickAction("Message Hermes", "menu-after-delete")
        XCTAssertFalse(springboard.buttons["Message Research Buddy"].exists, "the deleted Bot is still in the menu")
        XCUIDevice.shared.press(.home)
    }

    /// Windows get the quick actions' own scene delegate, so the app's other ways in are checked
    /// beside it: a pairing link with the app running and from a cold launch, and a notification's
    /// tap (as `-HERMES_PUSH_OPEN` plays it, since a simulator never draws Hermes's banners).
    @MainActor
    func testLinksAndNotificationTapsStillOpen() async throws {
        let link = try XCTUnwrap(URL(string: "hermesapp-dev://connect?v=1&name=Link%20Check&gateway=http%3A%2F%2F127.0.0.1%3A18699&key=dev-key-0123456789abcdef"))
        var app = launch("-HERMES_OPEN", "bots")
        try await Task.sleep(for: .seconds(4))
        app.open(link)
        try await expectPairing(in: app, "link-warm")
        app.terminate()

        XCUIDevice.shared.system.open(link)
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the link didn't open the app")
        try await expectPairing(in: app, "link-cold")
        app.terminate()

        app = launch("-HERMES_OPEN", "bots", "-HERMES_PUSH_OPEN", "botreply:researcher")
        let title = app.buttons.matching(NSPredicate(format: "identifier == 'botChatTitle' AND label BEGINSWITH 'Research Buddy,'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 45), "the notification's tap didn't open Research Buddy's chat")
        attach("notification-tap")
        app.terminate()
    }

    // MARK: - Helpers

    /// The pairing link's sheet asks to connect to its gateway. A launch from a link carries no
    /// test flags, so What's New is put away whenever it shows.
    @MainActor
    private func expectPairing(in app: XCUIApplication, _ screen: String) async throws {
        let sheet = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Link Check'")).firstMatch
        let whatsNew = app.buttons["Continue"]
        let deadline = Date.now.addingTimeInterval(30)
        while !sheet.exists && Date.now < deadline {
            if whatsNew.exists && whatsNew.isHittable { whatsNew.tap() }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(sheet.exists, "the pairing link's sheet didn't open")
        attach(screen)
    }

    @MainActor
    private func launch(_ flags: String...) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [
            "-HERMES_BOOTSTRAP_URL", gateway.absoluteString, "-HERMES_BOOTSTRAP_KEY", "dev-key-0123456789abcdef",
            "-HERMES_BOOTSTRAP_BACKEND", backend.absoluteString,
            "-HERMES_TIPS", "hide", "-HERMES_WHATS_NEW", "NO", "-HERMES_PASTEBOARD", "none",
        ] + flags
        app.launch()
        return app
    }

    /// Touches and holds the app's icon and waits for the named item in its menu.
    @MainActor
    @discardableResult
    private func quickAction(_ title: String, _ screen: String) throws -> XCUIElement {
        XCUIDevice.shared.press(.home)
        let icons = springboard.icons.matching(identifier: "Hermes Dev")
        XCTAssertTrue(icons.firstMatch.waitForExistence(timeout: 15), "the app's icon isn't on the Home Screen")
        // The icon can show twice (an iPad's Dock keeps recent apps) and a new install can land on
        // a later page, so press whichever copy is on screen.
        var icon = icons.allElementsBoundByIndex.first { $0.isHittable }
        var swipes = 0
        while icon == nil && swipes < 4 {
            springboard.swipeLeft()
            swipes += 1
            icon = icons.allElementsBoundByIndex.first { $0.isHittable }
        }
        let target = try XCTUnwrap(icon, "the app's icon isn't on screen")
        target.press(forDuration: 1.5)
        let item = springboard.buttons[title]
        XCTAssertTrue(item.waitForExistence(timeout: 10), "\(title) isn't in the icon's menu")
        attach(screen)
        return item
    }

    @MainActor
    private func expectBotChat(_ name: String, in app: XCUIApplication, _ screen: String) throws {
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "the app didn't open")
        let title = app.buttons.matching(NSPredicate(format: "identifier == 'botChatTitle' AND label BEGINSWITH %@", "\(name),")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 30), "\(name)'s chat didn't open")
        let deadline = Date.now.addingTimeInterval(10)
        while !composerHasFocus(in: app) && Date.now < deadline {
            RunLoop.current.run(until: .now.addingTimeInterval(0.25))
        }
        XCTAssertTrue(composerHasFocus(in: app), "the composer didn't take focus")
        attach(screen)
    }

    /// The composer is ready to type: its field holds the keyboard focus, or the keyboard is up
    /// (a simulator with a hardware keyboard hides the software one).
    @MainActor
    private func composerHasFocus(in app: XCUIApplication) -> Bool {
        let field = app.textViews.firstMatch
        let focus = field.exists && (field.value(forKey: "hasKeyboardFocus") as? Bool) == true
        return focus || app.keyboards.firstMatch.exists
    }

    @MainActor
    private func attach(_ name: String) {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "\(device)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    /// A mock-only switch on the backend, behind its session token as the app's own calls are.
    private func post(_ path: String, _ body: [String: any Sendable]) async throws -> Int? {
        let (page, _) = try await URLSession.shared.data(from: backend)
        let text = String(decoding: page, as: UTF8.self)
        guard let start = text.range(of: "__HERMES_SESSION_TOKEN__=\"")?.upperBound,
              let end = text[start...].firstIndex(of: "\"") else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: backend.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(String(text[start..<end]), forHTTPHeaderField: "X-Hermes-Session-Token")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode
    }
}
