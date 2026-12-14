import Foundation
#if os(macOS)
import Security
#endif

/// One image or file copied into the App Group container by the Share Extension.
public struct StagedShareAttachment: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case image
        case file
    }

    public var id: UUID
    public var kind: Kind
    public var filename: String
    /// Path relative to the share's own directory (`Shares/<shareID>/`); never contains `/`, `\`, or `..`.
    public var relativePath: String
    public var byteCount: Int

    public init(id: UUID = UUID(), kind: Kind, filename: String, relativePath: String, byteCount: Int) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.relativePath = relativePath
        self.byteCount = byteCount
    }
}

/// A share the person opened in Hermes from the Share Extension, waiting in the App Group until
/// Hermes stages it in the chosen chat's composer (`docs/composer.md` §8.4). Nothing in it is
/// sent until the person taps Send there.
public struct StagedShare: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var createdAt: Date
    public var destination: ShareDestination
    public var note: String
    public var sharedText: String?
    public var sharedURLs: [String]
    public var attachments: [StagedShareAttachment]

    public init(
        id: UUID = UUID(),
        createdAt: Date = .now,
        destination: ShareDestination,
        note: String = "",
        sharedText: String? = nil,
        sharedURLs: [String] = [],
        attachments: [StagedShareAttachment] = []
    ) {
        self.id = id
        self.createdAt = createdAt
        self.destination = destination
        self.note = note
        self.sharedText = sharedText
        self.sharedURLs = sharedURLs
        self.attachments = attachments
    }

    public var composedText: String {
        ShareMessageComposer.compose(note: note, sharedText: sharedText, sharedURLs: sharedURLs)
    }
}

/// Persists `ShareCatalog` and staged shares in the App Group shared with the Share Extension.
///
/// On iPhone and iPad the catalog lives in the App Group's defaults. On the Mac the app is not
/// sandboxed, so its suite defaults are not the extension's: there the catalog and the last pick
/// are files in the Shares folder of the group container instead (`docs/composer.md` §8.6).
public final class ShareStore: @unchecked Sendable {
    #if os(macOS)
    public static let current: ShareStore = {
        if let group = Bundle.main.object(forInfoDictionaryKey: shareAppGroupInfoKey) as? String,
           canUseAppGroup(group, signingTeamID: ownSigningTeamID()),
           let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
            return ShareStore(directory: container.appending(path: sharesFolder, directoryHint: .isDirectory))
        }
        return ShareStore(shared: .current)
    }()

    /// The team in this process's own code signature; nil for an ad-hoc signed build.
    private static func ownSigningTeamID() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
                == errSecSuccess,
              let info = info as? [String: Any]
        else { return nil }
        return info[kSecCodeInfoTeamIdentifier as String] as? String
    }
    #else
    public static let current = ShareStore(shared: .current)
    #endif

    /// The Info.plist key that names the Mac app's and Mac Share extension's App Group.
    public static let shareAppGroupInfoKey = "HermesShareAppGroup"

    /// Whether a Mac build may use its team-prefixed App Group: only when its signature carries
    /// that team. macOS protects a group container from a build without one (an ad-hoc Debug
    /// build), so such a build stays off it and keeps no catalog (`docs/composer.md` §8.6).
    public static func canUseAppGroup(_ group: String, signingTeamID: String?) -> Bool {
        guard let signingTeamID, !signingTeamID.isEmpty else { return false }
        return group.hasPrefix(signingTeamID + ".") && group.count > signingTeamID.count + 1
    }

    /// Shares left unclaimed longer than this are cleaned up automatically.
    public static let maxShareAge: TimeInterval = 7 * 86_400

    private static let catalogKey = "share.catalog"
    private static let lastPickedKey = "share.lastPicked"
    private static let sharesFolder = "Shares"
    private static let manifestFilename = "share.json"
    private static let catalogFilename = "catalog.json"
    private static let lastPickedFilename = "last-picked.txt"

    /// Nil when the store keeps everything in files in `baseDirectory` (the Mac).
    private let defaults: UserDefaults?
    private let baseDirectory: URL?
    private let fileManager: FileManager

    public init(shared: PushShared, fileManager: FileManager = .default) {
        self.defaults = shared.defaults
        self.baseDirectory = shared.container?.appending(path: Self.sharesFolder, directoryHint: .isDirectory)
        self.fileManager = fileManager
    }

    /// Tests: private suite and explicit directory on disk.
    public init(defaults: UserDefaults, directory: URL, fileManager: FileManager = .default) {
        self.defaults = defaults
        self.baseDirectory = directory
        self.fileManager = fileManager
    }

    /// A store kept entirely in `directory`, catalog included, so two processes that share only a
    /// folder (the Mac app and its Share extension) see the same catalog and shares.
    public init(directory: URL, fileManager: FileManager = .default) {
        self.defaults = nil
        self.baseDirectory = directory
        self.fileManager = fileManager
    }

    // MARK: Catalog

    public func catalog() -> ShareCatalog {
        guard let data = defaults.map({ $0.data(forKey: Self.catalogKey) }) ?? readFile(Self.catalogFilename),
              let decoded = try? JSONDecoder().decode(ShareCatalog.self, from: data)
        else { return ShareCatalog() }
        return decoded
    }

    public func saveCatalog(_ catalog: ShareCatalog) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        if let defaults {
            defaults.set(data, forKey: Self.catalogKey)
        } else {
            writeFile(Self.catalogFilename, data: data)
        }
    }

    /// The id of the Bot or chat last opened from the share sheet, its default next time
    /// (`docs/composer.md` §8.2).
    public var lastPickedDestinationID: String? {
        get {
            if let defaults { return defaults.string(forKey: Self.lastPickedKey) }
            return readFile(Self.lastPickedFilename).flatMap { String(data: $0, encoding: .utf8) }
        }
        set {
            if let defaults {
                defaults.set(newValue, forKey: Self.lastPickedKey)
            } else if let newValue {
                writeFile(Self.lastPickedFilename, data: Data(newValue.utf8))
            } else if let baseDirectory {
                try? fileManager.removeItem(at: baseDirectory.appending(path: Self.lastPickedFilename))
            }
        }
    }

    private func readFile(_ name: String) -> Data? {
        guard let baseDirectory else { return nil }
        return try? Data(contentsOf: baseDirectory.appending(path: name))
    }

    private func writeFile(_ name: String, data: Data) {
        guard let baseDirectory else { return }
        try? fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        try? data.write(to: baseDirectory.appending(path: name), options: .atomic)
    }

    // MARK: Staged shares

    /// Directory where the Share Extension writes attachments for `id` before calling `stage(_:)`.
    public func stagingDirectory(for id: UUID) -> URL? {
        guard let baseDirectory else { return nil }
        let dir = baseDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Writes the share manifest atomically so the main app never observes a half-written share.
    @discardableResult
    public func stage(_ share: StagedShare) -> Bool {
        guard let dir = stagingDirectory(for: share.id),
              let data = try? JSONEncoder().encode(share)
        else { return false }
        do {
            try data.write(to: dir.appending(path: Self.manifestFilename), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    public func load(id: UUID) -> StagedShare? {
        guard let baseDirectory else { return nil }
        let manifest = baseDirectory
            .appending(path: id.uuidString, directoryHint: .isDirectory)
            .appending(path: Self.manifestFilename)
        guard let data = try? Data(contentsOf: manifest),
              let share = try? JSONDecoder().decode(StagedShare.self, from: data)
        else { return nil }
        return share
    }

    /// All staged shares waiting to be delivered, oldest first. Expired shares are pruned, and so
    /// are folders a cancelled or interrupted share sheet left without a manifest once they are as
    /// old as an expired share.
    public func pendingShares(now: Date = .now) -> [StagedShare] {
        guard let baseDirectory,
              let entries = try? fileManager.contentsOfDirectory(
                  at: baseDirectory,
                  includingPropertiesForKeys: [.isDirectoryKey, .creationDateKey],
                  options: [.skipsHiddenFiles]
              )
        else { return [] }

        var result: [StagedShare] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let manifest = entry.appending(path: Self.manifestFilename)
            guard let data = try? Data(contentsOf: manifest),
                  let share = try? JSONDecoder().decode(StagedShare.self, from: data)
            else {
                let created = (try? entry.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
                if now.timeIntervalSince(created) > Self.maxShareAge { remove(id: id) }
                continue
            }
            if now.timeIntervalSince(share.createdAt) > Self.maxShareAge {
                remove(id: id)
                continue
            }
            result.append(share)
        }
        return result.sorted { $0.createdAt < $1.createdAt }
    }

    public func remove(id: UUID) {
        guard let baseDirectory else { return }
        let dir = baseDirectory.appending(path: id.uuidString, directoryHint: .isDirectory)
        try? fileManager.removeItem(at: dir)
    }

    /// Resolves a staged attachment inside its own share directory, rejecting path traversal.
    public func attachmentURL(for attachment: StagedShareAttachment, shareID: UUID) -> URL? {
        guard let baseDirectory else { return nil }
        let name = attachment.relativePath
        guard !name.isEmpty,
              !name.contains("/"),
              !name.contains("\\"),
              name != ".",
              name != ".."
        else { return nil }
        return baseDirectory
            .appending(path: shareID.uuidString, directoryHint: .isDirectory)
            .appending(path: name)
    }
}
