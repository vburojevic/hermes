import Foundation

/// The catalog feed, fetched and kept on this device (`docs/plugins.md` §4). Like Hermes's own
/// client (`hermes_cli/plugin_catalog.py`): a copy younger than six hours is used as it is; an older
/// one is refreshed, and kept when the refresh fails. A failed fetch isn't retried for a minute.
public actor PluginCatalogStore {
    public typealias Fetch = @Sendable (URL) async throws -> Data

    public static let feed = URL(string: "https://hermes-agent.nousresearch.com/docs/api/plugin-catalog.json")!

    private let url: URL
    private let cacheFile: URL?
    private let fetch: Fetch
    private let now: @Sendable () -> Date
    private var cached: (catalog: PluginCatalog, at: Date)?
    private var failedAt: Date?
    /// Why the last fetch failed, for the catalog's footer; nil once one succeeds.
    public private(set) var failure: PluginCatalogFailure?

    static let fresh: TimeInterval = 6 * 3600
    static let retryAfterFailure: TimeInterval = 60

    public init(url: URL = PluginCatalogStore.feed, cacheFile: URL?, now: @escaping @Sendable () -> Date = { .now },
                fetch: @escaping Fetch) {
        self.url = url
        self.cacheFile = cacheFile
        self.fetch = fetch
        self.now = now
    }

    /// The catalog, from memory, the file, or the feed; nil when none of them has it.
    public func catalog(refresh: Bool = false) async -> PluginCatalog? {
        if cached == nil, let cacheFile, let data = try? Data(contentsOf: cacheFile), let catalog = try? PluginCatalog(data: data) {
            let modified = (try? cacheFile.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            cached = (catalog, modified)
        }
        if let cached, !refresh, now().timeIntervalSince(cached.at) < Self.fresh { return cached.catalog }
        // A refresh is the person's Check Again, so it goes even within the minute.
        if !refresh, let failedAt, now().timeIntervalSince(failedAt) < Self.retryAfterFailure { return cached?.catalog }
        do {
            let data = try await fetch(url)
            let catalog = try PluginCatalog(data: data)
            cached = (catalog, now())
            failedAt = nil
            failure = nil
            if let cacheFile {
                try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? data.write(to: cacheFile, options: .atomic)
            }
            return catalog
        } catch {
            failedAt = now()
            failure = PluginCatalogFailure(error)
            return cached?.catalog
        }
    }
}

/// Why the catalog feed couldn't be read (`docs/errors.md` §11 plugin.catalogUnread).
public enum PluginCatalogFailure: Error, Equatable, Sendable {
    /// This device has no connection.
    case offline
    /// The feed's server name didn't resolve.
    case notFound
    /// The feed didn't answer in time.
    case timedOut
    /// The feed answered with a status other than 200.
    case status(Int)
    /// The feed answered, but not with a catalog the app can read.
    case unreadable
    /// Anything else.
    case other

    public init(_ error: any Error) {
        if let failure = error as? PluginCatalogFailure { self = failure; return }
        if error is DecodingError { self = .unreadable; return }
        let failure = error as NSError
        guard failure.domain == NSURLErrorDomain else {
            self = failure.domain == NSCocoaErrorDomain ? .unreadable : .other
            return
        }
        switch URLError.Code(rawValue: failure.code) {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: self = .offline
        case .cannotFindHost, .dnsLookupFailed: self = .notFound
        case .timedOut: self = .timedOut
        case .cannotParseResponse, .cannotDecodeContentData, .cannotDecodeRawData: self = .unreadable
        default: self = .other
        }
    }

    /// The cause in one sentence.
    public var cause: String {
        switch self {
        case .offline: String(localized: "This device is offline.")
        case .notFound: String(localized: "The catalog's address didn't resolve, so its server couldn't be found.")
        case .timedOut: String(localized: "The catalog didn't answer in time.")
        case .status(let code): String(localized: "The catalog answered \(code).")
        case .unreadable: String(localized: "The catalog answered with something the app can't read.")
        case .other: String(localized: "The catalog couldn't be reached.")
        }
    }
}
