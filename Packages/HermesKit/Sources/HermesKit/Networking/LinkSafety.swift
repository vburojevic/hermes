import Foundation
import ImageIO
import HermesMarkdown

/// Which links the app follows. Chat text, tool results and Board checks come from pages,
/// emails and files Hermes read, so a link in them is only followed to the web: never to this
/// app's own scheme (pairing, installs), to files or to other apps.
public enum WebLink {
    /// http or https.
    public static func isWeb(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return (scheme == "https" || scheme == "http") && url.host() != nil
    }

    /// A link in a chat: the web, and mail.
    public static func opensFromChat(_ url: URL) -> Bool {
        isWeb(url) || url.scheme?.lowercased() == "mailto"
    }

    /// On the gateway itself (`gatewayHosts`, `BotConfiguration.hosts`): a reply's picture from
    /// there shows by itself. One from anywhere else, this device's network included, waits for a
    /// tap: fetching it tells that server the chat was read, from where, and whatever its address
    /// carries, and a private address would let a reply send requests into whatever network this
    /// device is on.
    public static func isOnGateway(_ url: URL, gatewayHosts: Set<String>) -> Bool {
        isWeb(url) && (url.host().map { gatewayHosts.contains($0.lowercased()) } ?? false)
    }

    /// Whether a picture may travel this way: https anywhere, plain http only on a local network
    /// (on the internet it can be read and swapped in transit). Where it may come from without a
    /// tap is `isOnGateway`.
    public static func loadsByItself(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": url.host() != nil
        case "http": url.host().map(BotConfiguration.looksLocal) ?? false
        default: false
        }
    }
}

/// A file on the gateway that a reply names: a link to it (`[notes](/Users/me/notes.md)`,
/// `~/notes.md`, `file:///…`), or inline code that is one whole path to a file. It opens in the
/// chat's Inspector, read-only and through the gateway, which refuses `.env` files and credential
/// stores; never through the system or another app (`docs/inspector.md` §2). Only what's found
/// here becomes such a link: a reply that writes the app's own scheme gets nothing.
public enum GatewayFileLink {
    static let scheme = "x-hermes-gateway-file"

    /// A link's destination, when it names a file: an absolute or home path, or a local `file:` URL.
    public static func path(fromLink destination: String) -> String? {
        ReplyCard.filePath(fromLink: destination)
    }

    /// Inline code that is a whole path to a file, not a command or a route: it starts at `/` or
    /// `~/`, holds no shell characters, and ends in a file name with an extension. A trailing
    /// line number (`:42`, `:42:7`, `#L42`) is left out.
    public static func path(fromCode code: String) -> String? {
        let text = code.trimmingCharacters(in: .whitespaces)
        // Asked of every inline code span a reply draws: most aren't paths, and are told so
        // before the regular expressions run.
        guard text.hasPrefix("/") || text.hasPrefix("~/") else { return nil }
        guard !text.contains(where: { $0.isNewline || "*?$|;&<>`\"'".contains($0) }) else { return nil }
        let line = /(:\d+(:\d+)?|#L\d+(-L?\d+)?)$/
        return ReplyCard.file(text.replacing(line, with: ""))
    }

    /// The link the app gives such a path in a reply's text.
    public static func url(for path: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        return components.url
    }

    /// The path behind a link this app made (`url(for:)`).
    public static func path(from url: URL) -> String? {
        guard url.scheme == scheme, url.host() == "open" else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "path" }?.value
    }
}

/// Keeps a session's requests on the server they were made to. A redirect to another host or
/// port, or from https down to http, isn't followed, so a key or cookie sent with the request
/// never reaches a third party; the 3xx comes back as the answer instead. URLSession asks it for
/// a WebSocket's upgrade too, so the gateway's sockets open on a session with this delegate, never
/// on `URLSession.shared`, which follows every redirect.
public final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    public static let shared = SameOriginRedirects()

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard let from = task.originalRequest?.url, let to = request.url else { return nil }
        guard Self.allows(from: from, to: to) else { return nil }
        // URLSession copies the original's headers onto the redirect: access headers go back on
        // only for a gateway's own origin (an http to https upgrade is another origin).
        return GatewayAccessRegistry.shared.redirected(request, from: task.originalRequest)
    }

    /// A proxy in front of the gateway asks for a client certificate (`docs/connecting-and-voice.md`
    /// §11.9): the one being tried for this task, or the one saved for that gateway's origin, or
    /// none (the handshake then fails, `AccessRefusal.certificateNeeded`). Every other challenge,
    /// the server's own trust included, gets the system's handling.
    public func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let (disposition, credential) = Self.answer(challenge, for: task)
        completionHandler(disposition, credential)
    }

    /// What a challenge for `task` gets; nil `task` for a challenge that names none (a web view's).
    public static func answer(
        _ challenge: URLAuthenticationChallenge, for task: URLSessionTask?, registry: GatewayAccessRegistry = .shared
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        #if DEBUG
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust,
           DebugTrust.accepts(trust) {
            return (.useCredential, URLCredential(trust: trust))
        }
        #endif
        guard space.authenticationMethod == NSURLAuthenticationMethodClientCertificate else {
            return (.performDefaultHandling, nil)
        }
        let credential = registry.answerChallenge(
            for: task, host: space.host, port: space.port, isSecure: space.receivesCredentialSecurely
        )
        return credential.map { (.useCredential, $0) } ?? (.performDefaultHandling, nil)
    }

    /// A task that got an answer over TLS means its handshake went through, so the challenge
    /// noted for its origin no longer explains a failure there (`AccessRefusal.classify`).
    public func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        Self.noteAnswers(metrics)
    }

    static func noteAnswers(_ metrics: URLSessionTaskMetrics, registry: GatewayAccessRegistry = .shared) {
        for transaction in metrics.transactionMetrics where transaction.response != nil {
            if let url = transaction.request.url { registry.noteAnswered(url) }
        }
    }

    /// Same host; same scheme and port, or http upgraded to https. A WebSocket's ws counts as
    /// http and wss as https (a socket's Location may name either), so ws to wss is an upgrade
    /// and wss to ws or http is refused.
    public static func allows(from: URL, to: URL) -> Bool {
        guard let fromHost = from.host()?.lowercased(), fromHost == to.host()?.lowercased() else { return false }
        switch (web(from), web(to)) {
        case ("https", "https"), ("http", "http"):
            return port(of: from) == port(of: to)
        case ("http", "https"):
            return true
        default:
            return false
        }
    }

    private static func web(_ url: URL) -> String? {
        switch url.scheme?.lowercased() {
        case "ws": "http"
        case "wss": "https"
        case let scheme: scheme
        }
    }

    private static func port(of url: URL) -> Int? {
        url.port ?? (web(url) == "https" ? 443 : 80)
    }
}

/// Loads the app's remote pictures: a reply's or a sent message's, a widget's media, a Bot's
/// photo, an app's logo. Never on `URLSession.shared`, which follows every redirect: a picture the
/// rules let load (`WebLink`), on the gateway or after a tap that names its host, stays on that
/// server, so a redirect can't send the request to a third party or into this device's network.
/// Pictures carry no key and no cookie of the session's own; one on a gateway behind an access
/// gateway carries that gateway's access headers.
public enum RemotePicture {
    public enum Failure: Error, Equatable {
        /// Not an http or https URL.
        case notWeb
        /// The server didn't answer 2xx, a redirect to another server included.
        case status(Int)
        /// The answer wasn't a picture.
        case notAPicture
    }

    /// The longest side a picture is decoded at: the largest place one shows (a reply's, 480
    /// points) at 3×, with room to spare, so a huge file never decodes whole.
    public static let maxPixelSize = 2048

    /// Identity of a picture decode: its URL and the requested pixel square side (nil for full
    /// `maxPixelSize`). Tracking both ensures moving across displays or resizing re-decodes at
    /// the new resolution instead of reusing a smaller bitmap.
    public struct Request: Equatable, Hashable, Sendable {
        public let url: URL
        public let side: Int?

        public init(url: URL, side: Int?) {
            self.url = url
            self.side = side.flatMap { $0 > 0 ? $0 : nil }
        }

        public init(url: URL, filling points: CGFloat?, scale: CGFloat) {
            let scaled = points.flatMap { pointSize -> Int? in
                guard pointSize > 0, pointSize.isFinite, scale > 0, scale.isFinite else { return nil }
                return Int((pointSize * scale).rounded(.up))
            }
            self.init(url: url, side: scaled)
        }
    }

    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let folder = caches?.appending(path: Bundle.main.bundleIdentifier ?? "HermesKit", directoryHint: .isDirectory)
            .appending(path: "RemotePictures", directoryHint: .isDirectory)
        configuration.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 96 * 1024 * 1024, directory: folder)
        configuration.requestCachePolicy = .useProtocolCachePolicy
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    /// Fetches and decodes a picture, off the main actor. One shown in a small square (a face, a
    /// thumbnail, a logo) passes that square's side in pixels as `filling`, so it decodes at the
    /// size it's drawn rather than at `maxPixelSize`.
    public static func image(at url: URL, filling side: Int? = nil, in session: URLSession = RemotePicture.session) async throws -> CGImage {
        try decode(try await data(at: url, in: session), filling: side)
    }

    /// The picture's bytes, once the server answered 2xx.
    public static func data(at url: URL, in session: URLSession = RemotePicture.session) async throws -> Data {
        guard WebLink.isWeb(url) else { throw Failure.notWeb }
        // A picture on the gateway passes its access gateway like any other request; one anywhere
        // else gets nothing (`GatewayAccessRegistry`).
        let (data, response) = try await session.data(for: GatewayAccessRegistry.shared.prepared(URLRequest(url: url)))
        guard let http = response as? HTTPURLResponse else { throw Failure.notAPicture }
        guard (200..<300).contains(http.statusCode) else { throw Failure.status(http.statusCode) }
        return data
    }

    /// Decodes at most `maxPixelSize` on the longest side, upright. With `filling`, at most as
    /// large as covers a square of that many pixels.
    public static func decode(_ data: Data, filling side: Int? = nil) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.notAPicture }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelSize(filling: side, of: pixelDimensions(source)),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw Failure.notAPicture }
        return image
    }

    /// The longest side to decode a `width` × `height` picture at so its shorter side still covers
    /// a square of `side` pixels (a picture filling it is cropped, never stretched): never above
    /// `maxPixelSize` or the picture's own size. Without a side or its size, `maxPixelSize`.
    public static func pixelSize(filling side: Int?, of size: (width: Int, height: Int)?) -> Int {
        guard let side, side > 0, let size, size.width > 0, size.height > 0 else { return maxPixelSize }
        let long = max(size.width, size.height), short = min(size.width, size.height)
        let needed = Int(min((Double(side) * Double(long) / Double(short)).rounded(.up), Double(maxPixelSize)))
        return min(maxPixelSize, long, needed)
    }

    private static func pixelDimensions(_ source: CGImageSource) -> (width: Int, height: Int)? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        // Its orientation may swap the sides; the square they cover is the same either way.
        return (width, height)
    }
}

/// Streams a video at an https address for the player, a stretch at a time and in memory only
/// (docs/widgets.md §8): no URL cache, no cookies, no key, and redirects kept on the server it
/// was asked of. One on the gateway's host carries only its access gateway's headers.
public enum RemoteMedia {
    public static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 60
        return URLSession(configuration: configuration, delegate: SameOriginRedirects.shared, delegateQueue: nil)
    }()

    /// A picture to show whole in the viewer, read without the picture cache: it stops reading
    /// once it passes `MediaViewing.maxBytes` (docs/widgets.md §9.2).
    public static func picture(at url: URL, in session: URLSession = RemoteMedia.session) async throws -> Data {
        guard WebLink.isWeb(url) else { throw RemotePicture.Failure.notWeb }
        do {
            let download = try await ChunkedDownload.open(GatewayAccessRegistry.shared.prepared(URLRequest(url: url)), in: session)
            defer { download.cancel() }
            guard let http = download.response as? HTTPURLResponse else { throw RemotePicture.Failure.notAPicture }
            guard (200..<300).contains(http.statusCode) else { throw RemotePicture.Failure.status(http.statusCode) }
            if http.expectedContentLength > MediaViewing.maxBytes { throw MediaTooBig(bytes: http.expectedContentLength) }
            var data = Data()
            data.reserveCapacity(Int(max(http.expectedContentLength, 0)))
            for try await chunk in download.body {
                data.append(chunk)
                if Int64(data.count) > MediaViewing.maxBytes { throw MediaTooBig(bytes: Int64(data.count)) }
            }
            return data
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    /// One stretch of the video. A server that ignores Range (a 200) is refused before its body
    /// is read: the player needs byte ranges, and reading the whole file for every stretch would
    /// fetch it again on each one. A read the player let go of throws `CancellationError`.
    public static func range(at url: URL, range: ByteRange, in session: URLSession = RemoteMedia.session) async throws -> GatewayFileRange {
        guard url.scheme?.lowercased() == "https" else { throw RemotePicture.Failure.notWeb }
        var request = URLRequest(url: url)
        request.setValue(range.header, forHTTPHeaderField: "Range")
        do {
            let download = try await ChunkedDownload.open(GatewayAccessRegistry.shared.prepared(request), in: session)
            defer { download.cancel() }
            guard let http = download.response as? HTTPURLResponse else { throw RemotePicture.Failure.notAPicture }
            guard (200..<300).contains(http.statusCode) else { throw RemotePicture.Failure.status(http.statusCode) }
            guard http.statusCode == 206 else { throw RangesIgnored() }
            var data = Data()
            data.reserveCapacity(Int(min(max(http.expectedContentLength, 0), range.length)))
            for try await chunk in download.body {
                data.append(chunk)
                if Int64(data.count) > range.length { throw RangesIgnored() }
            }
            return GatewayFileRange(asked: range, data: data, response: http)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        }
    }

    /// The server sent more than the stretch asked, or the whole file: it can't stream.
    public struct RangesIgnored: Error, Equatable {}

    /// Whether a read ended because the player let it go (a seek, or the viewer closing), which
    /// is no failure to show.
    public static func isCancellation(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let error = error as? URLError, error.code == .cancelled { return true }
        return false
    }
}

/// Checks whether a Debug driver step is allowed to touch a workspace: both the gateway and its
/// Bot Mode backend must be loopback addresses on this Mac, and when `-HERMES_BOOTSTRAP_*` flags
/// are set they must point at the same local mock origins rather than a saved real gateway.
public enum LocalMockGuard {
    public static func isLoopback(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let rawHost = url.host()?.lowercased() else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    public static func sameOrigin(_ lhs: URL, _ rhs: URL) -> Bool {
        guard let lScheme = lhs.scheme?.lowercased(), let rScheme = rhs.scheme?.lowercased(), lScheme == rScheme,
              let lHost = lhs.host()?.lowercased(), let rHost = rhs.host()?.lowercased(), lHost == rHost
        else { return false }
        let lPort = lhs.port ?? (lScheme == "https" ? 443 : 80)
        let rPort = rhs.port ?? (rScheme == "https" ? 443 : 80)
        return lPort == rPort
    }

    public static func allows(
        gatewayURL: URL,
        backendURL: URL?,
        bootstrapGatewayURL: URL?,
        bootstrapBackendURL: URL?,
        mockToken: String?
    ) -> Bool {
        guard let mockToken, !mockToken.isEmpty else { return false }
        guard isLoopback(gatewayURL), let backendURL, isLoopback(backendURL) else { return false }
        if let bootstrapGatewayURL, !sameOrigin(gatewayURL, bootstrapGatewayURL) { return false }
        if let bootstrapBackendURL, !sameOrigin(backendURL, bootstrapBackendURL) { return false }
        return true
    }
}
