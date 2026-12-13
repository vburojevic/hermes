import Foundation
import HermesKit
import Observation

/// The chats where the person said yes to pages in replies (`docs/chat.md` §3b): asked once per
/// chat, remembered on this device. It keeps chat ids only, never a page or what it showed.
@MainActor
@Observable
final class PageConsentStore {
    static let shared = PageConsentStore()

    private static let key = "replyPages.consent"
    private let defaults: UserDefaults
    private(set) var consent: PreviewConsent

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        consent = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(PreviewConsent.self, from: $0) }
            ?? PreviewConsent()
    }

    func allows(_ chat: String) -> Bool { consent.allows(chat) }

    func allow(_ chat: String) {
        consent.allow(chat)
        save()
    }

    func forgetAll() {
        consent.forgetAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(consent) { defaults.set(data, forKey: Self.key) }
    }
}
