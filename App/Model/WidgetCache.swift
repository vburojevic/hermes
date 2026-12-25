import CryptoKit
import Foundation
import HermesKit
import Synchronization

/// Widget payloads kept on the device per gateway (Caches), so a reopened chat draws its cards
/// at once (`docs/widgets.md` §4). Private payloads are sealed with a key that never leaves this
/// device's Keychain, and nothing here is ever indexed (§8). Like the transcript cache, it only
/// saves a wait: everything in it is on the gateway too.
nonisolated enum WidgetCache {
    private static let writes = DispatchQueue(label: "co.caffeinatedcode.hermes.widget-cache", qos: .utility)
    private static let keychain = KeychainStore(service: "\(Bundle.main.bundleIdentifier ?? "co.caffeinatedcode.hermes").widgets")

    private static func folder(_ gateway: UUID) -> URL? {
        HermesStorage.cachesRoot
            .appending(path: "Widgets", directoryHint: .isDirectory)
            .appending(path: gateway.uuidString, directoryHint: .isDirectory)
    }

    /// A widget id is `w_` and letters or digits: safe as a file name as it is.
    private static func file(_ id: String, gateway: UUID, sealed: Bool) -> URL? {
        guard WidgetDirective.isWidgetID(id) else { return nil }
        return folder(gateway)?.appending(path: "\(id).\(sealed ? "sealed" : "json")")
    }

    static func save(_ json: JSONValue, result: WidgetReader.Result, gateway: UUID) {
        guard let id = result.id, let data = try? JSONEncoder().encode(json) else { return }
        let sealed = result.isPrivate
        guard let url = file(id, gateway: gateway, sealed: sealed), let other = file(id, gateway: gateway, sealed: !sealed) else { return }
        writes.async {
            let bytes: Data
            if sealed {
                guard let key = key(), let box = try? ChaChaPoly.seal(data, using: key) else { return }
                bytes = box.combined
            } else {
                bytes = data
            }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? bytes.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // A revision that changed its sensitivity leaves no copy in the other form.
            try? FileManager.default.removeItem(at: other)
        }
    }

    static func load(_ id: String, gateway: UUID) async -> JSONValue? {
        guard let plain = file(id, gateway: gateway, sealed: false), let sealed = file(id, gateway: gateway, sealed: true) else { return nil }
        return await Task.detached(priority: .userInitiated) {
            if let data = try? Data(contentsOf: plain) { return JSONValue.parse(data) }
            guard let data = try? Data(contentsOf: sealed), let key = key(),
                  let box = try? ChaChaPoly.SealedBox(combined: data), let opened = try? ChaChaPoly.open(box, using: key) else { return nil }
            return JSONValue.parse(opened)
        }.value
    }

    /// The gateway was removed: its widgets go too.
    static func removeAll(gateway: UUID) {
        // The gateway's chat pins go with it (`docs/widgets.md` §4.1).
        UserDefaults.standard.removeObject(forKey: pinsKey(gateway))
        guard let folder = folder(gateway) else { return }
        writes.async { try? FileManager.default.removeItem(at: folder) }
    }

    /// The sealing key once read, so each save and load doesn't go to the Keychain again.
    private static let readKey = Mutex<SymmetricKey?>(nil)

    /// The sealing key: made once, kept in the Keychain on this device only. Read and made under
    /// the lock, so a load and a save at the same moment never make two.
    private static func key() -> SymmetricKey? {
        readKey.withLock { cached in
            if let cached { return cached }
            if let stored = try? keychain.string(for: "cache-key"), let data = Data(base64Encoded: stored), data.count == 32 {
                cached = SymmetricKey(data: data)
                return cached
            }
            let key = SymmetricKey(size: .bits256)
            let data = key.withUnsafeBytes { Data($0) }
            guard (try? keychain.setString(data.base64EncodedString(), for: "cache-key")) != nil else { return nil }
            cached = key
            return key
        }
    }

    // MARK: - This device's answers and view state

    /// Mids this device sent: the newest few hundred are enough to know its own answers.
    static func loadMine(gateway: UUID) -> Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: "widgets.mine.\(gateway.uuidString)") ?? [])
    }

    static func saveMine(_ mids: Set<String>, gateway: UUID) {
        UserDefaults.standard.set(Array(mids.prefix(400)), forKey: "widgets.mine.\(gateway.uuidString)")
    }

    /// Widgets pinned to their chats (`docs/widgets.md` §4.1): references only (gateway, profile,
    /// chat, turn, widget id, revisions and times, a title that stays empty for a private widget),
    /// never a payload, so nothing a widget showed is kept here. The card is read from the store.
    static func loadPins(gateway: UUID) -> [PinnedWidgetRef] {
        guard let data = UserDefaults.standard.data(forKey: pinsKey(gateway)),
              let pins = try? JSONDecoder().decode([PinnedWidgetRef].self, from: data) else { return [] }
        return pins.scoped(gatewayID: gateway)
    }

    static func savePins(_ pins: [PinnedWidgetRef], gateway: UUID) {
        let kept = pins.scoped(gatewayID: gateway)
        guard !kept.isEmpty else { return UserDefaults.standard.removeObject(forKey: pinsKey(gateway)) }
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(kept.suffix(200))), forKey: pinsKey(gateway))
    }

    private static func pinsKey(_ gateway: UUID) -> String { "widgets.pins.\(gateway.uuidString)" }

    /// What the person has typed and picked in cards so far, sealed like private payloads: a form's
    /// draft answers are the private part of a private widget (security scan F35). Builds before
    /// this kept them in the clear in `views.json`. `fromLegacy` says the views came from there:
    /// that file is then their only copy, so it stays until `saveViews` has written the sealed one.
    static func loadViews(gateway: UUID) -> (views: [String: WidgetViewState], fromLegacy: Bool) {
        guard let folder = folder(gateway) else { return ([:], false) }
        let legacy = folder.appending(path: "views.json")
        if let bytes = try? Data(contentsOf: folder.appending(path: "views.sealed")), let key = key(),
           let box = try? ChaChaPoly.SealedBox(combined: bytes), let data = try? ChaChaPoly.open(box, using: key),
           let views = decodeViews(data) {
            try? FileManager.default.removeItem(at: legacy)
            return (views, false)
        }
        // One that can't be read now (the device is still locked) is left for the next launch.
        guard let data = try? Data(contentsOf: legacy) else { return ([:], false) }
        guard let views = decodeViews(data), !views.isEmpty else {
            // Empty or damaged: there is nothing in it to carry over.
            try? FileManager.default.removeItem(at: legacy)
            return ([:], false)
        }
        return (views, true)
    }

    private static func decodeViews(_ data: Data) -> [String: WidgetViewState]? {
        try? JSONDecoder().decode([String: WidgetViewState].self, from: data)
    }

    /// `loadViews` off the main thread (it reads the sealing key from the Keychain), queued now on
    /// the queue that saves them: a save made before it lands waits behind it, so the read finds
    /// the views (and any `views.json`) as the last run left them, and only one key is ever made.
    static func loadViewsInBackground(gateway: UUID, then done: @escaping @Sendable (_ views: [String: WidgetViewState], _ fromLegacy: Bool) -> Void) {
        writes.async {
            let saved = loadViews(gateway: gateway)
            done(saved.views, saved.fromLegacy)
        }
    }

    /// Encoded, sealed and written on the queue that loads them, after anything queued before.
    /// An older build's `views.json` goes only once the sealed copy is on disk. `wait` holds the
    /// caller until it's written, for an app about to quit.
    static func saveViews(_ views: [String: WidgetViewState], gateway: UUID, wait: Bool = false) {
        guard let folder = folder(gateway) else { return }
        let write: @Sendable () -> Void = {
            guard let data = try? JSONEncoder().encode(views), let key = key(), let box = try? ChaChaPoly.seal(data, using: key) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard (try? box.combined.write(to: folder.appending(path: "views.sealed"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return }
            try? FileManager.default.removeItem(at: folder.appending(path: "views.json"))
        }
        if wait { writes.sync(execute: write) } else { writes.async(execute: write) }
    }
}
