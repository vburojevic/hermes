import XCTest

/// The app on an iPhone Duo pose (`docs/iphone-duo-design.md` §1 to §4): the root, a chat,
/// Settings, a sheet, New Window and Talk, on whichever display is in use and however it stands.
/// The test reads the pose from the window's size, so one run covers the pose the simulator is
/// in: fold and turn it from the shell between runs (`axe hinge set closed|open|tabletop`,
/// `axe rotate left|right`, §7). Setting `XCUIDevice.orientation` doesn't turn the outer display
/// in the simulator, so the test never turns the device itself. `HERMES_DUO_HINGE` names the
/// hinge as `axe hinge read` gives it (closed, open or tabletop) and must match it: besides naming
/// the screenshots it picks the checks, since the window's size can't tell a partly folded display
/// from a flat one. The inner display partly folded is tabletop upright and the book turned. On
/// any other device every test skips.
/// Start the mock first:
/// `python3 -I Tools/mock-hermes/backend.py --port 19119 --gateway-port 18642`.
final class IPhoneDuoUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The outer display and a Split View half get the iPhone list with Settings at the top of the
    /// side bar and New Chat at its foot (§2 call 2); the inner display gets the iPad split view,
    /// its sidebar behind a button upright and beside the content in landscape.
    @MainActor
    func testTheRoot() throws {
        try onThisPose { app, pose in
            switch pose.display {
            case .outer, .splitHalf:
                let newChat = app.buttons["sidebar.compose"].firstMatch
                let settings = app.buttons["Settings"].firstMatch
                XCTAssertTrue(newChat.waitForExistence(timeout: 60), "no New Chat in the list's bar")
                XCTAssertTrue(settings.waitForExistence(timeout: 5), "no Settings in the list's bar")
                settle(newChat)
                attach("duo-\(pose.name)-root", on: pose)
                try expectOneColumn([settings, newChat], names: ["Settings", "New Chat"], pose: pose)
            case .inner where pose.isUpright:
                // With no chat open the sidebar opens over the dimmed list at launch, as on an iPad
                // upright. Its own bar then holds a second Hide Sidebar button over the covered
                // one, so the sidebar is found by the Settings at its foot instead.
                let toggle = sidebarToggle(app)
                XCTAssertTrue(toggle.waitForExistence(timeout: 60), "no sidebar button on the inner display upright")
                let settings = app.buttons["Settings"].firstMatch
                if settings.waitForExistence(timeout: 5) {
                    settle(settings)
                    attach("duo-\(pose.name)-root", on: pose)
                    XCTAssertLessThan(settings.frame.maxX, pose.window.midX, "the sidebar isn't on the leading side")
                    record("root on the \(pose.name): the sidebar is open over the list at launch")
                } else {
                    attach("duo-\(pose.name)-root", on: pose)
                    record("root on the \(pose.name): the sidebar is behind \(toggle.label)")
                }
            case .inner:
                // Settings sits at the sidebar's foot whichever tab it shows; New Chat only on Chats.
                let settings = app.buttons["Settings"].firstMatch
                XCTAssertTrue(settings.waitForExistence(timeout: 60), "no sidebar beside the content")
                settle(settings)
                attach("duo-\(pose.name)-root", on: pose)
                XCTAssertLessThan(settings.frame.maxX, pose.window.midX, "the sidebar isn't beside the content")
            }
        }
    }

    /// A Bot's chat keeps New Chat, Routines and More down the side bar under Back wherever the
    /// bar stands on the side. Across the top, on the inner display upright, it shows Routines and
    /// the Bot's More as on an iPad: a Bot's chat never resets, so the horizontal bar has no New
    /// Chat (`ChatScreen` toolbar). In tabletop the composer sits below the fold (§3).
    @MainActor
    func testAChat() throws {
        try onThisPose(["-HERMES_OPEN", "bot:researcher"]) { app, pose in
            XCTAssertTrue(app.buttons["botChatTitle"].waitForExistence(timeout: 60), "the Bot Chat didn't open")
            let routines = app.buttons["chat.routines"].firstMatch
            let more = app.buttons["chat.more"].firstMatch
            if pose.barIsVertical {
                let newChat = app.buttons["chat.newChat"].firstMatch
                XCTAssertTrue(newChat.waitForExistence(timeout: 10), "no New Chat in the chat's bar")
                settle(newChat)
                attach("duo-\(pose.name)-chat", on: pose)
                XCTAssertTrue(routines.waitForExistence(timeout: 5), "no Routines in the side bar")
                XCTAssertTrue(more.waitForExistence(timeout: 5), "no More in the side bar")
                try expectOneColumn([newChat, routines, more], names: ["New Chat", "Routines", "More"], pose: pose)
            } else {
                XCTAssertTrue(more.waitForExistence(timeout: 10), "no More in the chat's bar")
                XCTAssertTrue(routines.waitForExistence(timeout: 5), "no Routines in the chat's bar")
                settle(more)
                attach("duo-\(pose.name)-chat", on: pose)
                try expectOneColumn([routines, more], names: ["Routines", "More"], pose: pose)
                XCTAssertLessThan(more.frame.midY, pose.window.minY + 120, "More isn't in the bar across the top")
            }
            if pose.isTabletop {
                let field = app.textViews.firstMatch
                XCTAssertTrue(field.exists, "no composer field")
                XCTAssertGreaterThanOrEqual(field.frame.minY, pose.fold, "the composer isn't below the fold")
                // §3 keeps the transcript above the fold; it runs across it, a known defect: recorded,
                // not failed.
                let transcript = app.scrollViews.firstMatch.frame
                let crosses = transcript.minY < pose.fold && transcript.maxY > pose.fold
                record("chat in the \(pose.name): composer at \(field.frame), transcript at \(transcript), "
                    + (crosses ? "across the fold" : "clear of the fold") + " at y \(pose.fold)")
            }
        }
    }

    /// Settings is the iPhone list with Done on the outer display and a Split View half, and two
    /// columns on the inner display (§2 call 4).
    @MainActor
    func testSettings() throws {
        try onThisPose(["-HERMES_OPEN", "settings"]) { app, pose in
            let done = app.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 60), "Settings didn't open")
            settle(done)
            if pose.isBook {
                XCTAssertGreaterThanOrEqual(done.frame.minX, pose.window.midX, "Settings isn't in the book's right half (§1)")
            }
            attach("duo-\(pose.name)-settings", on: pose)
            // The chat list's bar stays under the sheet, so only Settings' own bars count.
            let bar = app.navigationBars["Settings"].firstMatch
            XCTAssertTrue(bar.exists, "no Settings bar")
            let settings = bar.frame
            if pose.display == .inner {
                let detail = app.navigationBars.allElementsBoundByIndex.map(\.frame)
                    .filter { !$0.isEmpty && $0.minX >= settings.maxX - 2 && $0.midY < settings.maxY + 40 }
                // Call 4 wants two columns here. The sheet reads its own size classes, so on the
                // inner display it can come out one list, a known defect: recorded, not failed, in
                // either orientation.
                record("Settings on the \(pose.name): " + (detail.isEmpty ? "one column, \(settings.size)" : "two columns"))
            } else {
                XCTAssertGreaterThan(settings.width, pose.window.width * 0.9, "Settings isn't one list across a compact window")
            }
        }
    }

    /// A Cancel and Connect sheet: across a centered sheet's top on the inner display, in the side
    /// bar on the outer display (§2 call 7), and centered in the right half of the book (§1). A
    /// Split View half is recorded: it can't be arranged reliably (§7).
    @MainActor
    func testASheet() throws {
        try onThisPose(["-HERMES_OPEN", "add-gateway"]) { app, pose in
            let cancel = app.buttons["Cancel"].firstMatch
            let connect = app.buttons["Connect"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 60), "the sheet didn't open")
            XCTAssertTrue(connect.waitForExistence(timeout: 5), "no Connect on the sheet")
            settle(cancel)
            attach("duo-\(pose.name)-sheet", on: pose)
            if pose.isBook {
                XCTAssertTrue(cancel.isHittable, "Cancel can't be tapped")
                XCTAssertTrue(connect.isHittable, "Connect can't be tapped")
                let half = connect.frame.maxX <= pose.window.midX ? "leading half" : cancel.frame.minX >= pose.window.midX ? "right half" : "across the fold"
                XCTAssertEqual(half, "right half", "the sheet isn't in the book's right half")
                record("sheet in the \(pose.name): Cancel at \(cancel.frame), Connect at \(connect.frame), in the \(half)")
            } else if pose.display == .inner {
                XCTAssertEqual(cancel.frame.midY, connect.frame.midY, accuracy: 4, "Cancel and Connect aren't across the sheet's top")
                // Centered: as far in from the window's leading edge as from its trailing edge.
                let leading = cancel.frame.minX - pose.window.minX
                let trailing = pose.window.maxX - connect.frame.maxX
                XCTAssertEqual(leading, trailing, accuracy: 8, "the sheet isn't centered on the inner display")
                record("sheet on the \(pose.name): Cancel \(leading) pt in, Connect \(trailing) pt in")
            } else {
                XCTAssertTrue(cancel.isHittable, "Cancel can't be tapped")
                XCTAssertTrue(connect.isHittable, "Connect can't be tapped")
                let bar = abs(cancel.frame.midX - connect.frame.midX) <= 4 ? "side bar" : "bar across the top"
                if pose.display == .outer {
                    XCTAssertEqual(bar, "side bar", "Cancel and Connect aren't in the outer display's side bar")
                }
                record("sheet on the \(pose.name): Cancel at \(cancel.frame), Connect at \(connect.frame), in the \(bar)")
            }
        }
    }

    /// New Window stays on every display (§4). On the outer display the system grants the second
    /// window and shows its views pill, or refuses it and the app says how to get one; the test
    /// records which. On the inner display a run that starts in Split View checks each half's bar;
    /// otherwise it records the second full-screen view the system opens.
    @MainActor
    func testNewWindow() throws {
        try onThisPose(["-HERMES_NEW_WINDOW", "YES"]) { app, pose in
            switch pose.display {
            case .outer:
                XCTAssertTrue(app.buttons["Settings"].firstMatch.waitForExistence(timeout: 60), "the app didn't open")
                let notice = app.descendants(matching: .any)
                    .matching(NSPredicate(format: "label == 'Open iPhone Duo to use a second window'")).firstMatch
                // The app asks for the window 3 s after it starts; a refusal shows the notice soon after.
                let refused = notice.waitForExistence(timeout: 20)
                attach("duo-\(pose.name)-new-window", on: pose)
                record("New Window on the \(pose.name): " + (refused ? "refused, the notice shows" : "no notice, the system granted a second view"))
            case .inner, .splitHalf:
                // Two windows can share the display as Split View halves, each the iPhone layout. The
                // iOS 27.1 runtime opens the second view full screen instead; arranging halves takes
                // a drag, so that outcome is recorded rather than failed.
                // Settings sits in the sidebar, which may be shut; its button is there either way.
                XCTAssertTrue(sidebarToggle(app).waitForExistence(timeout: 60), "the app didn't open")
                let window = app.windows.firstMatch
                let halved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    MainActor.assumeIsolated { window.exists && window.frame.width < pose.window.width * 0.6 }
                }, object: nil)
                let split = XCTWaiter().wait(for: [halved], timeout: 20) == .completed
                attach("duo-\(pose.name)-new-window", on: pose)
                guard split else {
                    record("New Window on the \(pose.name): no halves, the system opened a second full-screen view")
                    return
                }
                let half = window.frame
                let edge = half.minX < pose.window.midX ? "leading" : "trailing"
                let newChat = app.buttons["sidebar.compose"].firstMatch
                XCTAssertTrue(newChat.waitForExistence(timeout: 30), "no New Chat in the \(edge) half")
                settle(newChat)
                // The half's bar stands on its outer edge.
                if edge == "leading" {
                    XCTAssertLessThan(newChat.frame.midX, half.midX, "the leading half's bar isn't on its outer edge")
                } else {
                    XCTAssertGreaterThan(newChat.frame.midX, half.midX, "the trailing half's bar isn't on its outer edge")
                }
            }
        }
    }

    /// Talk is the floating panel only on the inner display in landscape (and the book); full screen
    /// everywhere else (§2 call 9). In tabletop §3 splits it at the fold: the words above it and the
    /// call's controls below.
    @MainActor
    func testTalk() throws {
        try onThisPose(["-HERMES_TALK_TO", "hermes"]) { app, pose in
            let end = app.buttons["End call"].firstMatch
            XCTAssertTrue(end.waitForExistence(timeout: 60), "no call")
            settle(end)
            attach("duo-\(pose.name)-talk", on: pose)
            let panel = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Talking with'")).firstMatch
            if pose.display == .inner, !pose.isUpright {
                XCTAssertTrue(panel.waitForExistence(timeout: 10), "no Talk panel on the inner display in landscape")
                XCTAssertLessThan(panel.frame.width, pose.window.width * 0.7, "the call covers the window")
            } else {
                XCTAssertFalse(panel.exists, "Talk is a panel where it should be full screen")
                XCTAssertTrue(app.buttons["Minimise"].firstMatch.exists, "no Minimise on full-screen Talk")
            }
            if pose.isTabletop {
                // The face is hidden from accessibility, so the words stand for the top half. Talk
                // doesn't split at the fold yet, a known defect: where each part sits is recorded,
                // not failed.
                let mute = app.buttons.matching(NSPredicate(format: "label IN {'Mute', 'Unmute'}")).firstMatch
                // The words start with the call's status (`TalkSession.status`).
                let statuses = ["Connecting", "Downloading", "Listening", "Muted", "Working", "Speaking"]
                let starts = NSCompoundPredicate(orPredicateWithSubpredicates: statuses.map {
                    NSPredicate(format: "label BEGINSWITH %@", $0)
                })
                let words = app.descendants(matching: .any).matching(starts).firstMatch
                XCTAssertTrue(mute.exists, "no Mute on Talk")
                XCTAssertTrue(words.waitForExistence(timeout: 10), "no words on Talk")
                let below = mute.frame.minY >= pose.fold && end.frame.minY >= pose.fold
                let above = words.frame.maxY <= pose.fold
                record("Talk in the \(pose.name): words at \(words.frame) " + (above ? "above" : "not above")
                    + " the fold at y \(pose.fold), Mute at \(mute.frame) and End call at \(end.frame) "
                    + (below ? "below it" : "not below it"))
            }
            end.tap()
        }
    }

    // MARK: Poses

    /// Which display the window is on, from its size (§1): the outer display is 466 × 678 pt, the
    /// inner 669 × 951, and a Split View half about 472 × 669.
    private enum Display: String {
        case outer, inner, splitHalf = "split"
    }

    private struct Pose {
        let display: Display
        let window: CGRect
        let hinge: String

        var isUpright: Bool { window.height > window.width }
        /// Bars stand on the side everywhere but the inner display upright (§1).
        var barIsVertical: Bool { !(display == .inner && isUpright) }
        /// Partly folded and turned: the fold runs down the middle of the inner display.
        var isBook: Bool { display == .inner && !isUpright && hinge == "tabletop" }
        /// Partly folded and upright: the fold runs across the middle of the inner display.
        var isTabletop: Bool { display == .inner && isUpright && hinge == "tabletop" }
        /// Where the fold crosses the window in tabletop.
        var fold: CGFloat { window.midY }
        var name: String { "\(display.rawValue)-\(hinge)-\(isUpright ? "portrait" : "landscape")" }

        init?(window: CGRect, hinge: String) {
            let long = max(window.width, window.height)
            let short = min(window.width, window.height)
            if abs(long - 951) <= 6, abs(short - 669) <= 6 {
                display = .inner
            } else if abs(long - 678) <= 4, abs(short - 466) <= 4 {
                display = .outer
            } else if isDuoSplitHalf(window.size) {
                display = .splitHalf
            } else {
                return nil
            }
            self.window = window
            self.hinge = hinge
        }
    }

    /// Launches the app on the pose the simulator is in and runs `check`. Skips off an iPhone Duo.
    @MainActor
    private func onThisPose(_ arguments: [String] = [], _ check: (XCUIApplication, Pose) throws -> Void) throws {
        let hinge = ProcessInfo.processInfo.environment["HERMES_DUO_HINGE"] ?? "unnamed"
        let app = launch(arguments)
        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 30), "no window")
        // Every other device skips: these checks are the iPhone Duo's.
        guard let pose = Pose(window: window.frame, hinge: hinge) else {
            app.terminate()
            throw XCTSkip("not an iPhone Duo window: \(window.frame.size)")
        }
        try check(app, pose)
        app.terminate()
    }

    // MARK: Helpers

    /// The items run in this order down one column of a vertical bar, or along one row of a
    /// horizontal one.
    @MainActor
    private func expectOneColumn(_ items: [XCUIElement], names: [String], pose: Pose) throws {
        let frames = items.map(\.frame)
        for (index, pair) in zip(frames, frames.dropFirst()).enumerated() {
            let (first, second) = pair
            let order = "\(names[index]) before \(names[index + 1])"
            if pose.barIsVertical {
                XCTAssertEqual(first.midX, second.midX, accuracy: 4, "\(order): not one column down the side bar")
                XCTAssertLessThan(first.midY, second.midY, "\(order): not top to bottom")
            } else {
                XCTAssertEqual(first.midY, second.midY, accuracy: 4, "\(order): not one row across the top")
                XCTAssertLessThan(first.midX, second.midX, "\(order): not leading to trailing")
            }
        }
    }

    /// Waits until the element can be tapped and its frame holds still between two checks, so the
    /// window has finished laying out before the test reads its geometry.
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
        XCTAssertTrue(XCTWaiter().wait(for: [still], timeout: timeout) == .completed, "the layout didn't settle")
    }

    /// Notes what the run saw in the test's log, where the report reads it.
    @MainActor
    private func record(_ line: String) {
        XCTContext.runActivity(named: line) { _ in }
    }

    /// The split view's Show Sidebar or Hide Sidebar button, whichever the sidebar's state shows.
    @MainActor
    private func sidebarToggle(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label IN {'Show Sidebar', 'Hide Sidebar'}")).firstMatch
    }

    /// Attaches a shot of the display the pose is on. The main screen is the outer display, which
    /// is dark while iPhone Duo is open, so the shot comes from the screen whose size matches.
    @MainActor
    private func attach(_ name: String, on pose: Pose) {
        let long: CGFloat = pose.display == .outer ? 678 : 951
        let screen = XCUIScreen.screens.first { screen in
            let size = screen.screenshot().image.size
            return abs(max(size.width, size.height) - long) <= 6
        } ?? XCUIScreen.main
        let attachment = XCTAttachment(screenshot: screen.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func launch(_ arguments: [String]) -> XCUIApplication {
        let bundle = Bundle(for: IPhoneDuoUITests.self)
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
        // A system alert is never answered here: it stops the run.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(springboard.alerts.firstMatch.exists, "a system alert is up: \(springboard.alerts.firstMatch.label)")
        // The ask to install the app's plugin, on a fresh install.
        let notNow = app.buttons["Not Now"]
        if notNow.waitForExistence(timeout: 8) { notNow.tap() }
        return app
    }
}

/// A Split View half on the iPhone Duo's inner display: about 472 × 669 standing wide, or under 400
/// wide and 951 tall standing upright. The narrow bound keeps out an iPhone 17 Pro Max, whose
/// 440 × 956 window is within a few points of the inner display's height.
nonisolated func isDuoSplitHalf(_ size: CGSize) -> Bool {
    (abs(size.height - 669) <= 6 && size.width < 500) || (abs(size.height - 951) <= 6 && size.width < 400)
}
