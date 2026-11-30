import Foundation

/// `<scheme>://chat?gateway=<id>&session=<id>`: a tap on a turn's Live Activity opens its chat
/// (`docs/notifications.md` §4). It lives here, not in HermesKit, because the widget builds it.
///
/// It names a chat and nothing more: no title, message, address or key. Any app or page can send
/// it, so opening it only shows a chat the gateway already has, and never sends, answers or starts
/// anything.
public struct ChatLink: Equatable, Sendable {
    public var gateway: UUID
    public var session: String

    public init(gateway: UUID, session: String) {
        self.gateway = gateway
        self.session = session
    }

    /// The link in the scheme this build answers (the widget has no `PairingLink`).
    public func url(scheme: String) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "chat"
        // Encoded by hand: `URLQueryItem` leaves `&`, `=` and `+` in a value as they are, and a
        // session id is the gateway's to choose, so only unreserved characters go unencoded.
        let encoded = session.addingPercentEncoding(withAllowedCharacters: Self.valueCharacters) ?? ""
        components.percentEncodedQuery = "gateway=\(gateway.uuidString)&session=\(encoded)"
        // Every part is valid by construction, so the components always make a URL.
        return components.url!
    }

    /// Reads a link in one of `acceptedSchemes` (the app passes `PairingLink.acceptedSchemes`).
    /// Anything else, or a link missing either id, is nil; items it doesn't know are ignored.
    public init?(url: URL, acceptedSchemes: Set<String>) {
        guard let scheme = url.scheme?.lowercased(), acceptedSchemes.contains(scheme),
              url.host()?.lowercased() == "chat",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let gateway = items.first(where: { $0.name == "gateway" })?.value.flatMap(UUID.init(uuidString:)),
              let session = items.first(where: { $0.name == "session" })?.value, !session.isEmpty
        else { return nil }
        self.init(gateway: gateway, session: session)
    }

    /// What a query value may carry unencoded: the unreserved characters.
    private static let valueCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
}
