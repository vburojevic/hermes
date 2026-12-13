import Foundation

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

/// A share the person confirmed with Send in the Share Extension, waiting in the App Group for
/// Hermes to deliver through the composer's upload and send path (`docs/composer.md` §8).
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
public final class ShareStore: @unchecked Sendable {
    #if os(macOS)
    public static let current: ShareStore = {
        let group = (Bundle.main.object(forInfoDictionaryKey: "HermesShareAppGroup") as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        let container = group.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        return ShareStore(directory: container?.appending(path: sharesFolder, directoryHint: .isDirectory))
    }()
    #else
    public static let current = ShareStore(shared: .current)
    #endif

    /// Shares left unclaimed longer than this are cleaned up automatically.
    public static let maxShareAge: TimeInterval = 7 * 86_400

    private static let catalogKey = "share.catalog"
    private static let sharesFolder = "Shares"
    private static let manifestFilename = "share.json"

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

    init(directory: URL?, fileManager: FileManager = .default) {
        self.defaults = nil
        self.baseDirectory = directory
        self.fileManager = fileManager
    }

    // MARK: Catalog

    public func catalog() -> ShareCatalog {
        let data = if let defaults {
            defaults.data(forKey: Self.catalogKey)
        } else {
            catalogURL.flatMap { try? Data(contentsOf: $0) }
        }
        guard let data,
              let decoded = try? JSONDecoder().decode(ShareCatalog.self, from: data)
        else { return ShareCatalog() }
        return decoded
    }

    public func saveCatalog(_ catalog: ShareCatalog) {
        guard let data = try? JSONEncoder().encode(catalog) else { return }
        if let defaults {
            defaults.set(data, forKey: Self.catalogKey)
        } else if let baseDirectory, let catalogURL {
            do {
                try fileManager.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
                try data.write(to: catalogURL, options: .atomic)
            } catch {
                return
            }
        }
    }

    private var catalogURL: URL? {
        baseDirectory?.appending(path: "catalog.json")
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

    /// All staged shares waiting to be delivered, oldest first. Expired entries are pruned.
    public func pendingShares(now: Date = .now) -> [StagedShare] {
        guard let baseDirectory,
              let entries = try? fileManager.contentsOfDirectory(
                  at: baseDirectory,
                  includingPropertiesForKeys: [.isDirectoryKey],
                  options: [.skipsHiddenFiles]
              )
        else { return [] }

        var result: [StagedShare] = []
        for entry in entries {
            guard let id = UUID(uuidString: entry.lastPathComponent) else { continue }
            let manifest = entry.appending(path: Self.manifestFilename)
            guard let data = try? Data(contentsOf: manifest),
                  let share = try? JSONDecoder().decode(StagedShare.self, from: data)
            else { continue }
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
