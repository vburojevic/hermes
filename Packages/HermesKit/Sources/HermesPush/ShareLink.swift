import Foundation

/// `<scheme>://share?id=<uuid>`: the Share Extension hands a staged share off to the app
/// (`docs/composer.md` §8). It lives in `HermesPush` because the extension builds it.
///
/// The link carries only the staged share's UUID, never text, links or file paths: the app reads
/// the payload from its own App Group container (`ShareStore`), so an untrusted app calling this
/// scheme with an arbitrary id does nothing.
public struct ShareLink: Equatable, Sendable {
    public var id: UUID

    public init(id: UUID) {
        self.id = id
    }

    public func url(scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "share"
        components.percentEncodedQuery = "id=\(id.uuidString)"
        return components.url!
    }

    /// Reads a link in one of `acceptedSchemes` (`PairingLink.acceptedSchemes`). Anything else, or
    /// a missing or invalid UUID, is nil; unknown query items are ignored.
    public init?(url: URL, acceptedSchemes: Set<String>) {
        guard let scheme = url.scheme?.lowercased(), acceptedSchemes.contains(scheme),
              url.host()?.lowercased() == "share",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:))
        else { return nil }
        self.init(id: id)
    }
}
