import Foundation

/// What a window request does (`docs/architecture.md`, "Windows and scenes"). Only New Window asks
/// the system for another scene; every other way into Hermes reuses the window that's open. When
/// the system refuses a second window, the request falls back to this window with a passing
/// notice, as the design's `duoOuterNewWindow` and `duoOuterOpenedHere` say.
public enum SceneActivation {
    /// A way into Hermes that could open a window.
    public enum Entry: CaseIterable, Sendable {
        /// New Window (⌥⌘N) with nothing to show in it.
        case newWindow
        /// A window request that carries something to open, such as a chat.
        case newWindowWithContent
        /// Hermes starting.
        case launch
        /// Hermes coming back from the background.
        case foreground
        /// A tap on a notification.
        case notice
        /// A `hermesapp://` link.
        case link
        /// A tap on a widget, which arrives as a link.
        case widget
    }

    /// How the system answered a request for another scene.
    public enum Outcome: CaseIterable, Sendable {
        /// The system opened the window.
        case granted
        /// The system can open windows, but not here and now.
        case refused
        /// The app can't have a second window on this device.
        case unsupported

        /// `UISceneErrorDomain`, spelled out so HermesKit needs no UIKit.
        public static let sceneErrorDomain = "UISceneErrorDomain"

        /// The outcome a request's error stands for (`UISceneErrorCode`: 0 is
        /// `multipleScenesNotSupported`, 1 is `requestDenied`). Any other error still means no
        /// window opened, so it counts as refused.
        public init(errorDomain: String, code: Int) {
            if errorDomain == Self.sceneErrorDomain, code == 0 {
                self = .unsupported
            } else {
                self = .refused
            }
        }
    }

    /// What Hermes does for a way in, before the system answers.
    public enum Route: Equatable, Sendable {
        /// Ask the system for another scene.
        case requestScene
        /// Stay in the window that's open; nothing asks for a window.
        case reuseThisWindow
    }

    /// The passing notice a request that fell back to this window shows (`memoryNotice`).
    public enum Notice: Equatable, Sendable {
        /// A plain New Window the system couldn't place.
        case openForSecondWindow
        /// A request with content, opened in this window instead.
        case openedHere

        public var text: String {
            switch self {
            case .openForSecondWindow: "Open iPhone Duo to use a second window"
            case .openedHere: "Opened in this window"
            }
        }

        public var symbol: String { "rectangle.on.rectangle" }

        /// How long the notice stays, as Memory's do.
        public static let duration: Duration = .seconds(4)
    }

    /// Where a way in ends up once the system has answered.
    public enum Result: Equatable, Sendable {
        /// A new window shows it.
        case newWindow
        /// This window shows it; `notice` is what the person is told, if anything.
        case thisWindow(notice: Notice?)
    }

    public static func route(for entry: Entry) -> Route {
        switch entry {
        case .newWindow, .newWindowWithContent: .requestScene
        case .launch, .foreground, .notice, .link, .widget: .reuseThisWindow
        }
    }

    /// The result of `entry` when the system answered `outcome`. A way in that never asks for a
    /// window ends in this window whatever the system would have said.
    public static func result(for entry: Entry, outcome: Outcome) -> Result {
        guard route(for: entry) == .requestScene else { return .thisWindow(notice: nil) }
        if outcome == .granted { return .newWindow }
        return .thisWindow(notice: entry == .newWindowWithContent ? .openedHere : .openForSecondWindow)
    }
}
