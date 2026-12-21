import Foundation
import Security

/// Everything that can go wrong talking to a gateway, phrased for people.
public enum HermesError: Error, Sendable, Equatable, LocalizedError {
    case missingAPIKey
    /// The Keychain can't confirm yet where the key may go (`BotStore.isVerified`), so it isn't read,
    /// or it refused the key's own read. `status` is the `OSStatus` it refused with, when one was
    /// recorded, so a locked device can say so (`docs/errors.md` §6.2 `key.keychainRead`).
    case keychainUnavailable(status: OSStatus? = nil)
    case unauthorized
    case notFound(message: String?)
    case rateLimited
    case gatewayRestarting
    case requestTooLarge
    case server(status: Int, code: String?, message: String?)
    case unreachable(host: String, reason: Reason)
    case invalidResponse(String)
    case unsupportedServer
    /// An access gateway or a proxy in front of Hermes stopped the request before Hermes saw it
    /// (`AccessRefusal`, `docs/connecting-and-voice.md` §11.2).
    case accessRefused(host: String, AccessRefusal)

    public enum Reason: Sendable, Equatable {
        /// Nothing accepted the connection on the port (ECONNREFUSED): the computer was found.
        case cannotConnect
        /// No route to the host (EHOSTUNREACH, ENETUNREACH): a network or a firewall is in the way.
        case noRoute
        case timedOut, offline, connectionLost, insecure
        /// The secure connection failed for a reason other than the certificate.
        case tls
        /// The server's certificate isn't one this device trusts.
        case certificate(Certificate)
        /// Something answered that doesn't speak HTTP: the port belongs to another service.
        case badResponse
        /// Anything else, by its `URLError` code (`docs/errors.md` §5.2 `conn.other`).
        case other(code: Int)
        /// The host's name couldn't be looked up on this device, so nothing was tried: a typo, or
        /// a resolver that isn't there (Tailscale connected without its MagicDNS resolver).
        case nameNotFound
        /// A setting on this device is in the way, not the network or the gateway.
        case mobileDataOff, wifiOff, localNetworkDenied
    }

    /// What's wrong with a server's certificate.
    public enum Certificate: Sendable, Equatable {
        case untrusted, expired, notYetValid

        /// A TLS failure's status, as the three the app tells apart: Secure Transport's handshake
        /// codes (`SecureTransport.h`) and the trust evaluation's (`SecBase.h`). Nil for a
        /// failure that isn't the certificate's.
        init?(status: OSStatus) {
            switch status {
            case -9814, errSecCertificateExpired: self = .expired // errSSLCertExpired
            case -9815, errSecCertificateNotValidYet: self = .notYetValid // errSSLCertNotYetValid
            // errSSLXCertChainInvalid, BadCert, UnknownRootCert, NoRootCert, and a name mismatch.
            case -9807, -9808, -9812, -9813, errSecHostNameMismatch, errSecNotTrusted: self = .untrusted
            default: return nil
            }
        }
    }

    /// The failure as one sentence, from the error catalog (`Problem`), so a banner and an
    /// error's own text never drift apart. Hermes's own words stay where it gave them.
    public var errorDescription: String? {
        switch self {
        case .server(_, let code, let message?):
            // The API server's store refusals carry their bare reason as the message.
            if let code, message == code, let words = Self.storeRefusals[code] { return words }
            if isRefusal || !Problem.looksLikePage(message) { return message }
        case .notFound(let message?) where !Problem.looksLikePage(message) && message != "404: Not Found":
            return message
        default:
            break
        }
        return problem.message
    }

    /// The cause and the fix from the same catalog row, or nil when it has neither. A cause that
    /// is already the description (Hermes's own words) isn't said twice.
    public var recoverySuggestion: String? {
        recoverySuggestion(in: Problem.Context())
    }

    /// The same, in the words of one gateway on this device, so a banner says what the sidebar's
    /// card says (a Tailscale name that can't be found reads differently with Tailscale up).
    public func recoverySuggestion(in context: Problem.Context) -> String? {
        let problem = Problem.of(self, in: context)
        let cause = problem.cause == errorDescription ? nil : problem.cause
        let parts = [cause].compactMap { $0 } + problem.fix
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// The catalog row for this error, named for the host it carries.
    public var problem: Problem {
        Problem.of(self, in: Problem.Context())
    }

    /// The access gateway's or proxy's refusal, when that's what this is.
    public var accessRefusal: AccessRefusal? {
        if case .accessRefused(_, let refusal) = self { refusal } else { nil }
    }

    /// Hermes refused a message, in its words (`SendRefusal.line`).
    public static func refused(_ line: String) -> HermesError {
        .server(status: 409, code: "refused", message: line)
    }

    /// Hermes refused the request for a reason of its own (a 409 or 429 from the API server, a
    /// store refusal, a 4090 the app can't wait out) rather than failing: the chat shows it in
    /// Hermes's words, never as a red error.
    public var isRefusal: Bool {
        guard case .server(let status, let code, _) = self else { return false }
        return status == 409 || status == 429 || code.map { Self.storeRefusals[$0] != nil } ?? false
    }

    /// Whether sending it again right away can help: not for a chat Hermes no longer has, one only
    /// the gateway's own connection can take, or a message with more photos than Hermes takes
    /// (`refusalRow` then has no Try Again).
    public var refusalOffersRetry: Bool {
        guard case .server(_, let code, _) = self else { return false }
        return code != "not_found" && code != "permission_denied" && code != Self.photoLimitCode
    }

    /// The code of `PromptSubmitContract.photoLimitRefusal`, the app's own refusal.
    static let photoLimitCode = "photo_limit"

    /// The API server's refusals that come with only their reason (hermes-agent
    /// `gateway/platforms/api_server_authority_runs.py`), in words. Hermes answers the last three
    /// with a 503 and `Retry-After: 1`: its storage was busy, its runtime is retiring (a
    /// restart, or a profile it parked), or the chat changed between looking it up and taking
    /// the message. Asking again helps with each. The first two also answer an approval, a
    /// question's answer and Stop, so their words don't assume a message; `chain_moved` comes
    /// only from taking a message (`docs/errors.md` §8.3).
    static let storeRefusals: [String: String] = [
        "permission_denied": "This chat belongs to the gateway's own chats, so it can't take a message over the API server. Send it again when the connection to the gateway is back.",
        "queue_full": "Hermes already has as many messages waiting in this chat as it takes. Send it again when some have run.",
        "admission_conflict": "Hermes is settling another message in this chat. Send it again in a moment.",
        "not_found": "Hermes doesn't have this chat any more.",
        "storage_unavailable": "Hermes couldn't save this chat just now. Try again in a moment.",
        "runtime_draining": "Hermes isn't taking requests right now, usually because it's restarting. Try again in a moment.",
        "chain_moved": "This chat changed while Hermes was taking your message. Send it again.",
    ]

    /// An address on a local network (private IPv4 ranges, link-local, `.local` names), which
    /// needs local network access (TN3179). Tailnet addresses aren't: they go over the VPN.
    public static func isLocalNetwork(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host.hasSuffix(".local") || host.hasPrefix("fe80:") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard octets.count == 4, octets.allSatisfy({ $0 != nil }), let first = octets[0], let second = octets[1] else { return false }
        switch first {
        case 10: return true
        case 172: return (16...31).contains(second)
        case 192: return second == 168
        case 169: return second == 254
        default: return false
        }
    }

    /// A Tailscale MagicDNS name or tailnet address (100.64.0.0/10), reachable only while
    /// Tailscale is on.
    public static func isTailnet(_ host: String) -> Bool {
        let host = host.lowercased()
        if host.hasSuffix(".ts.net") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard octets.count == 4, let first = octets[0], let second = octets[1], octets.allSatisfy({ $0 != nil }) else { return false }
        return first == 100 && (64...127).contains(second)
    }

    /// Whether retrying the same request later could succeed.
    /// The gateway didn't answer in time (as opposed to being unreachable or refusing).
    public var isTimeout: Bool {
        if case .unreachable(_, .timedOut) = self { true } else { false }
    }

    public var isTransient: Bool {
        switch self {
        case .rateLimited, .gatewayRestarting, .unreachable, .keychainUnavailable: true
        case .server(let status, _, _): status >= 500
        default: false
        }
    }

    /// Whether a connection kept in the background should keep trying after this. Besides the
    /// transient failures, a proxy's certificate refusal: the app reads it from a TLS failure, and
    /// on TLS 1.3 that can't be told for sure from a connection that dropped just then, so the
    /// certificate state shows while the checks go on (`docs/connecting-and-voice.md` §11.9).
    public var keepsChecking: Bool {
        switch self {
        case .accessRefused(_, .certificateNeeded), .accessRefused(_, .certificateRejected),
             .accessRefused(_, .certificateExpired):
            true
        default:
            isTransient
        }
    }

    /// An access gateway answered and turned the app away for a sign-in or a token: no retry gets
    /// through until the person signs in or fixes Access, so reconnect loops stop and wait for
    /// that (`docs/connecting-and-voice.md` §11.10).
    public var waitsForAccess: Bool {
        accessRefusal != nil && !keepsChecking
    }

    /// `afterAnswer` says the request already had its answer when it failed (a stream that
    /// dropped): its handshake went through, so the failure is never a proxy's refusal, however
    /// recently that origin asked for a certificate.
    public static func from(urlError: URLError, host: String, afterAnswer: Bool = false) -> HermesError {
        if !afterAnswer, let refusal = AccessRefusal.classify(urlError) { return .accessRefused(host: host, refusal) }
        return .unreachable(host: host, reason: reason(of: urlError))
    }

    /// The reason a `URLError` stands for. A connect that failed is told apart by its POSIX code:
    /// refused (the computer was found) isn't the same as no route to it (`docs/errors.md` §3.2).
    static func reason(of urlError: URLError) -> Reason {
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff: .offline
        case .timedOut: .timedOut
        case .networkConnectionLost: .connectionLost
        case .appTransportSecurityRequiresSecureConnection: .insecure
        case .secureConnectionFailed: certificate(of: urlError).map(Reason.certificate) ?? .tls
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot: .certificate(.untrusted)
        case .serverCertificateHasBadDate: .certificate(.expired)
        case .serverCertificateNotYetValid: .certificate(.notYetValid)
        case .cannotFindHost, .dnsLookupFailed: .nameNotFound
        case .cannotConnectToHost:
            [EHOSTUNREACH, ENETUNREACH].contains(posixCode(of: urlError)) ? .noRoute : .cannotConnect
        case .badServerResponse: .badResponse
        default: .other(code: urlError.code.rawValue)
        }
    }

    /// What's wrong with the certificate behind a failed handshake (`docs/errors.md` §3.2
    /// `chk.tls`): the handshake's own code when it carries one, else the server's trust
    /// evaluated again. Nil when the certificate checks out, or there's nothing to read.
    static func certificate(of urlError: URLError) -> Certificate? {
        if let status = streamCode(of: urlError, domain: 3), let certificate = Certificate(status: OSStatus(status)) {
            return certificate
        }
        guard let value = urlError.userInfo[NSURLErrorFailingURLPeerTrustErrorKey],
              CFGetTypeID(value as CFTypeRef) == SecTrustGetTypeID() else { return nil }
        let trust = value as! SecTrust
        var failure: CFError?
        guard !SecTrustEvaluateWithError(trust, &failure), let failure else { return nil }
        return Certificate(status: OSStatus(CFErrorGetCode(failure))) ?? .untrusted
    }

    /// The code a `URLError`'s stream error carries in a domain (1 POSIX, 3 SSL), on the error
    /// itself or on its underlying error.
    static func streamCode(of urlError: URLError, domain: Int) -> Int? {
        for info in [urlError.userInfo, (urlError.userInfo[NSUnderlyingErrorKey] as? NSError)?.userInfo ?? [:]] {
            if info["_kCFStreamErrorDomainKey"] as? Int == domain, let code = info["_kCFStreamErrorCodeKey"] as? Int {
                return code
            }
        }
        return nil
    }

    /// The POSIX error under a `URLError`, from its stream error or its underlying error.
    static func posixCode(of urlError: URLError) -> Int32? {
        if urlError.userInfo["_kCFStreamErrorDomainKey"] as? Int == 1, let code = urlError.userInfo["_kCFStreamErrorCodeKey"] as? Int {
            return Int32(code)
        }
        if let underlying = urlError.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return Int32(underlying.code)
        }
        return streamCode(of: urlError, domain: 1).map(Int32.init)
    }

    /// Maps an HTTP error response to a request to `url`: an access gateway's refusal first
    /// (`AccessRefusal.classify`), so its sign-in page is never read as Hermes's own 401, then
    /// Hermes's answer (`from(status:body:contentType:)`).
    static func from(_ response: HTTPURLResponse, body: Data, url: URL?) -> HermesError {
        if let refusal = AccessRefusal.classify(response, body: body, to: url) {
            return .accessRefused(host: url?.host() ?? response.url?.host() ?? "", refusal)
        }
        return from(status: response.statusCode, body: body, contentType: response.value(forHTTPHeaderField: "Content-Type"))
    }

    /// Maps an HTTP error response, decoding whichever error envelope the route used.
    static func from(status: Int, body: Data, contentType: String?) -> HermesError {
        var code: String?
        var message: String?
        if contentType?.contains("json") == true || body.first == UInt8(ascii: "{"),
           let envelope = JSONValue.parse(body) {
            if let text = envelope["error"]?.stringValue {
                message = text
            } else if let error = envelope["error"] {
                message = error["message"]?.stringValue
                code = error["code"]?.stringValue
            }
        } else if let text = String(data: body.prefix(300), encoding: .utf8), !text.isEmpty {
            message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        switch (status, code) {
        case (401, _), (403, _): return .unauthorized
        case (413, _), (_, "body_too_large"): return .requestTooLarge
        case (429, _): return .rateLimited
        case (503, "gateway_draining"): return .gatewayRestarting
        case (404, _):
            if message == "404: Not Found" { return .unsupportedServer }
            return .notFound(message: message)
        default:
            return .server(status: status, code: code, message: message)
        }
    }
}
