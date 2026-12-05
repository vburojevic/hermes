@testable import HermesKit
import Testing

/// Only New Window asks for another window; launch, coming back, a notification, a link and a
/// widget reuse the open one, and a request the system can't place falls back to this window with
/// the design's notice (`docs/architecture.md`, "Windows and scenes").
@Suite("Scene activation")
struct SceneActivationTests {
    typealias Entry = SceneActivation.Entry
    typealias Outcome = SceneActivation.Outcome

    @Test("Only a window request asks the system for a scene")
    func routes() {
        #expect(SceneActivation.route(for: .newWindow) == .requestScene)
        #expect(SceneActivation.route(for: .newWindowWithContent) == .requestScene)
        for entry in [Entry.launch, .foreground, .notice, .link, .widget] {
            #expect(SceneActivation.route(for: entry) == .reuseThisWindow, "\(entry)")
        }
    }

    @Test("New Window opens a window when the system grants it", arguments: [Entry.newWindow, .newWindowWithContent])
    func granted(entry: Entry) {
        #expect(SceneActivation.result(for: entry, outcome: .granted) == .newWindow)
    }

    @Test("A plain New Window the system can't place stays here and says to open iPhone Duo",
          arguments: [Outcome.refused, .unsupported])
    func plainRequestFallsBack(outcome: Outcome) {
        #expect(SceneActivation.result(for: .newWindow, outcome: outcome) == .thisWindow(notice: .openForSecondWindow))
    }

    @Test("A request with content the system can't place opens it here and says so",
          arguments: [Outcome.refused, .unsupported])
    func contentRequestOpensHere(outcome: Outcome) {
        #expect(SceneActivation.result(for: .newWindowWithContent, outcome: outcome) == .thisWindow(notice: .openedHere))
    }

    @Test("Launch, coming back, a notice, a link and a widget never add a window, whatever the system says",
          arguments: [Entry.launch, .foreground, .notice, .link, .widget], Outcome.allCases)
    func reusesThisWindow(entry: Entry, outcome: Outcome) {
        #expect(SceneActivation.result(for: entry, outcome: outcome) == .thisWindow(notice: nil))
    }

    @Test("Every way in on every outcome has a result")
    func everyCombination() {
        var newWindows = 0
        for entry in Entry.allCases {
            for outcome in Outcome.allCases where SceneActivation.result(for: entry, outcome: outcome) == .newWindow {
                newWindows += 1
            }
        }
        // New Window and a request with content, each only when granted.
        #expect(newWindows == 2)
        #expect(Entry.allCases.count == 7)
        #expect(Outcome.allCases.count == 3)
    }

    @Test("The system's scene errors map to refused and unsupported")
    func errors() {
        #expect(Outcome(errorDomain: "UISceneErrorDomain", code: 0) == .unsupported)
        #expect(Outcome(errorDomain: "UISceneErrorDomain", code: 1) == .refused)
        #expect(Outcome(errorDomain: "UISceneErrorDomain", code: 100) == .refused)
        #expect(Outcome(errorDomain: "NSCocoaErrorDomain", code: 0) == .refused)
    }

    @Test("The notices carry the design's words, glyph and time")
    func notices() {
        #expect(SceneActivation.Notice.openForSecondWindow.text == "Open iPhone Duo to use a second window")
        #expect(SceneActivation.Notice.openedHere.text == "Opened in this window")
        #expect(SceneActivation.Notice.openForSecondWindow.symbol == "rectangle.on.rectangle")
        #expect(SceneActivation.Notice.duration == .seconds(4))
    }
}
