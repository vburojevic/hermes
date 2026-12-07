#if os(iOS)
import HermesKit
import SwiftUI
import UIKit

enum BotQuickActions {
    private static let messageBot = "co.caffeinatedcode.hermes.message-bot"

    static func publish(_ shortcuts: [BotMessageShortcut]) {
        UIApplication.shared.shortcutItems = shortcuts.map { shortcut in
            UIApplicationShortcutItem(
                type: messageBot,
                localizedTitle: String(localized: "Message \(shortcut.title)"),
                localizedSubtitle: nil,
                icon: UIApplicationShortcutIcon(systemImageName: "message"),
                userInfo: ["gateway": shortcut.target.gatewayID.uuidString as NSString,
                           "profile": shortcut.target.profile as NSString]
            )
        }
    }

    static func target(for item: UIApplicationShortcutItem) -> BotMessageShortcut.Target? {
        guard item.type == messageBot else { return nil }
        return BotMessageShortcut.Target(gatewayID: item.userInfo?["gateway"] as? String,
                                         profile: item.userInfo?["profile"] as? String)
    }
}

final class BotQuickActionSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published var pending: BotMessageShortcut.Target?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { pending = BotQuickActions.target(for: item) }
    }

    func windowScene(
        _ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        pending = BotQuickActions.target(for: shortcutItem)
        completionHandler(pending != nil)
    }
}
#endif
