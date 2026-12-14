import Foundation

/// A card for a link to a service people share in chats (docs/chat.md §3a), read from the address
/// alone: the reply never fetches the page, a preview or an icon, so showing one makes no request.
/// Tapping it opens the address in the browser through `WebLink`, like any other link.
public struct LinkCard: Hashable, Sendable {
    public enum Service: String, Hashable, Sendable, CaseIterable {
        case youTube = "YouTube"
        case vimeo = "Vimeo"
        case spotify = "Spotify"
        case soundCloud = "SoundCloud"
        case gitHub = "GitHub"
        case bilibili = "Bilibili"
    }

    public let service: Service
    /// What the link points at, from its path: "Video · from 1:24", "swiftlang/swift · Pull
    /// request 72104".
    public let title: String
    /// The address as shown, without its scheme or `www.`.
    public let address: String
    public let url: URL

    /// A card for `url`, or nil when it isn't an http(s) link to one of the services.
    public init?(url: URL) {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              var host = url.host()?.lowercased() else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        let path = url.path().split(separator: "/").map { $0.removingPercentEncoding ?? String($0) }
        let query = Self.query(url)

        let reading: (Service, String)?
        switch host {
        case "youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be", "youtube-nocookie.com":
            reading = Self.youTube(host: host, path: path, query: query).map { (.youTube, $0) }
        case "vimeo.com", "player.vimeo.com":
            reading = Self.vimeo(host: host, path: path).map { (.vimeo, $0) }
        case "open.spotify.com":
            reading = Self.spotify(path: path).map { (.spotify, $0) }
        case "soundcloud.com", "m.soundcloud.com", "on.soundcloud.com":
            reading = Self.soundCloud(path: path).map { (.soundCloud, $0) }
        case "github.com", "gist.github.com":
            reading = Self.gitHub(host: host, path: path).map { (.gitHub, $0) }
        case "bilibili.com", "m.bilibili.com", "b23.tv", "space.bilibili.com", "live.bilibili.com":
            reading = Self.bilibili(host: host, path: path, query: query).map { (.bilibili, $0) }
        default:
            reading = nil
        }
        guard let (service, title) = reading else { return nil }
        self.service = service
        self.title = title
        self.url = url
        self.address = Self.shownAddress(url)
    }

    static func shownAddress(_ url: URL) -> String {
        var text = url.absoluteString
        for prefix in ["https://", "http://"] where text.lowercased().hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.lowercased().hasPrefix("www.") { text.removeFirst(4) }
        if text.hasSuffix("/") { text.removeLast() }
        return text
    }

    private static func query(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.reduce(into: [:]) { result, item in
            if result[item.name] == nil { result[item.name] = item.value ?? "" }
        }
    }

    // MARK: Services

    private static func youTube(host: String, path: [String], query: [String: String]) -> String? {
        let start = query["t"].flatMap(Self.seconds).map { " · from \(Self.clock($0))" } ?? ""
        if host == "youtu.be" { return path.isEmpty ? nil : "Video" + start }
        switch path.first {
        case "watch": return query["v"] == nil ? nil : "Video" + start
        case "shorts": return path.count > 1 ? "Short" : nil
        case "live": return path.count > 1 ? "Live video" : nil
        case "embed": return path.count > 1 ? "Video" + start : nil
        case "playlist": return query["list"] == nil ? nil : "Playlist"
        case let first? where first.hasPrefix("@"): return "Channel · \(first)"
        case "channel", "c", "user": return path.count > 1 ? "Channel" : nil
        default: return nil
        }
    }

    private static func vimeo(host: String, path: [String]) -> String? {
        if host == "player.vimeo.com" { return path.first == "video" && path.count > 1 ? "Video" : nil }
        guard let first = path.first else { return nil }
        if first.allSatisfy(\.isNumber) { return "Video" }
        if first == "channels" || first == "showcase" { return path.count > 1 ? "Channel" : nil }
        return vimeoPages.contains(first.lowercased()) ? nil : "Channel"
    }

    /// Vimeo's own pages, which share the first path segment with people's channels.
    private static let vimeoPages: Set<String> = [
        "about", "blog", "categories", "create", "enterprise", "features", "help", "jobs", "join",
        "live", "log_in", "login", "manage", "ondemand", "partners", "pricing", "search", "settings",
        "solutions", "stock", "upgrade", "upload", "watch",
    ]

    private static func spotify(path: [String]) -> String? {
        // Localized links carry a language segment first: /intl-de/track/…
        let parts = path.first?.hasPrefix("intl-") == true ? Array(path.dropFirst()) : path
        guard parts.count > 1 else { return nil }
        return switch parts[0] {
        case "track": "Track"
        case "album": "Album"
        case "playlist": "Playlist"
        case "artist": "Artist"
        case "episode": "Episode"
        case "show": "Podcast"
        default: nil
        }
    }

    private static func soundCloud(path: [String]) -> String? {
        guard let user = path.first, !Self.soundCloudReserved.contains(user) else { return nil }
        if path.count == 1 { return "Profile" }
        if path[1] == "sets" { return path.count > 2 ? "Playlist" : nil }
        return "Track · \(path[1])"
    }

    private static let soundCloudReserved: Set<String> = [
        "discover", "search", "stream", "upload", "you", "settings", "pages", "charts",
    ]

    private static func gitHub(host: String, path: [String]) -> String? {
        if host == "gist.github.com" { return path.isEmpty ? nil : "Gist" }
        guard let owner = path.first, !Self.gitHubReserved.contains(owner) else { return nil }
        guard path.count > 1 else { return owner }
        let repository = "\(owner)/\(path[1])"
        guard path.count > 2 else { return repository }
        let rest = Array(path.dropFirst(2))
        let detail: String? = switch rest[0] {
        case "pull" where rest.count > 1: "Pull request \(rest[1])"
        case "issues" where rest.count > 1: "Issue \(rest[1])"
        case "issues": "Issues"
        case "pulls": "Pull requests"
        case "commit" where rest.count > 1: "Commit \(rest[1].prefix(7))"
        case "releases" where rest.count > 2 && rest[1] == "tag": "Release \(rest[2])"
        case "releases": "Releases"
        case "discussions" where rest.count > 1: "Discussion \(rest[1])"
        case "blob", "tree": rest.count > 2 ? rest.dropFirst(2).joined(separator: "/") : nil
        case "actions": "Actions"
        case "wiki": "Wiki"
        default: nil
        }
        return detail.map { "\(repository) · \($0)" } ?? repository
    }

    private static let gitHubReserved: Set<String> = [
        "settings", "notifications", "login", "logout", "search", "marketplace", "explore",
        "topics", "features", "pricing", "sponsors", "orgs", "new", "about",
    ]

    private static func bilibili(host: String, path: [String], query: [String: String]) -> String? {
        switch host {
        case "b23.tv": return path.isEmpty ? nil : "Video"
        case "space.bilibili.com": return path.isEmpty ? nil : "Channel"
        case "live.bilibili.com": return path.isEmpty ? nil : "Live"
        default:
            guard path.count > 1, path[0] == "video" else { return nil }
            let id = path[1].lowercased()
            guard id.hasPrefix("bv") || id.hasPrefix("av") else { return nil }
            if let part = query["p"].flatMap(Int.init), part > 1 { return "Video · part \(part)" }
            return "Video"
        }
    }

    /// A YouTube start time: `84`, `84s` or `1m24s`.
    static func seconds(_ text: String) -> Int? {
        if let plain = Int(text) { return plain }
        var total = 0
        var number = ""
        for character in text.lowercased() {
            if character.isNumber {
                number.append(character)
            } else {
                guard let value = Int(number) else { return nil }
                switch character {
                case "h": total += value * 3600
                case "m": total += value * 60
                case "s": total += value
                default: return nil
                }
                number = ""
            }
        }
        return number.isEmpty && total > 0 ? total : nil
    }

    static func clock(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = seconds / 60 % 60
        let rest = seconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, rest)
            : String(format: "%d:%02d", minutes, rest)
    }
}
