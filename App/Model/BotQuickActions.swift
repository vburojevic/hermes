#if os(iOS)
import HermesKit
import SwiftUI
import UIKit

/// "Message <Bot>" on the app icon's Home Screen menu (`docs/bots-groups-skills.md` §1.1).
enum BotQuickActions {
    /// Replaces the app's quick actions. The system keeps them after the app quits, so this runs
    /// whenever the list changes, and a tap is checked again before it opens anything.
    static func publish(_ shortcuts: [BotMessageShortcut]) {
        UIApplication.shared.shortcutItems = shortcuts.map { shortcut in
            UIApplicationShortcutItem(
                type: BotMessageShortcut.type,
                localizedTitle: String(localized: "Message \(shortcut.title)"),
                localizedSubtitle: shortcut.subtitle,
                icon: UIApplicationShortcutIcon(systemImageName: "message"),
                userInfo: shortcut.userInfo.mapValues { $0 as NSString }
            )
        }
    }

    static func target(for item: UIApplicationShortcutItem) -> BotMessageShortcut.Target? {
        let userInfo = (item.userInfo ?? [:]).compactMapValues { $0 as? String }
        return BotMessageShortcut.Target(type: item.type, userInfo: userInfo)
    }
}

/// One tap of a "Message <Bot>" quick action. A new value each time, so tapping the same Bot again
/// opens it again.
struct BotShortcutRequest: Equatable {
    let id = UUID()
    let target: BotMessageShortcut.Target
    /// The Bot widget's Chat: opens the Bot Chat without the keyboard, and a Bot that's gone
    /// shows the Bots list (`docs/bots-groups-skills.md` §1.1a).
    var fromWidget = false
}

/// Each window's scene delegate, for the quick action that launched or woke it. SwiftUI keeps its
/// own scene handling (URLs, user activities) and hands this object to the window's views.
final class BotQuickActionSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published var request: BotShortcutRequest?

    /// Cold launch: the item arrives with the scene's connection options.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { take(item) }
    }

    /// Warm launch: the app was in the background or suspended.
    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(take(shortcutItem))
    }

    @discardableResult
    private func take(_ item: UIApplicationShortcutItem) -> Bool {
        guard let target = BotQuickActions.target(for: item) else { return false }
        request = BotShortcutRequest(target: target)
        return true
    }
}
#endif
