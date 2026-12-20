import Foundation

/// Where Hermes Agent 1.0's backend runs chats: on the gateway it relays them to, or inside
/// itself while the gateway can't take them (`/api/status` `session_relay`, `docs/setup.md` §4.25).
/// Older backends don't send it, and the row stays hidden.
public enum SessionRelay: Hashable, Sendable {
    /// Chats run on the gateway.
    case ready
    /// The backend is bringing the gateway up: before its first dial, or while the gateway says
    /// it's starting and its deadline hasn't passed.
    case starting
    /// The gateway can't take chats, and the backend has nothing to stand in for it. `reason` is
    /// Hermes's own (`gateway_absent:runtime_exited`, `dial_failed`…).
    case down(reason: String?)
    /// The backend runs chats itself for now, without what only the gateway gives them.
    case local(reason: String?)

    /// `session_relay` from `/api/status`; nil when it's missing or in a state this app doesn't
    /// know, so the row hides rather than guess.
    public init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        let reason = json["reason"]?.stringValue
        if json["mode"]?.stringValue == "local" {
            self = .local(reason: reason)
            return
        }
        switch json["state"]?.stringValue {
        case "ready": self = .ready
        case "starting": self = .starting
        case "local": self = .local(reason: reason)
        case "unavailable":
            self = Self.isStarting(reason) ? .starting : .down(reason: reason)
        default: return nil
        }
    }

    /// While the gateway is starting, Setup reads `/api/status` again this often, and gives up
    /// after `rereadLimit` reads (two minutes, twice Hermes's own minute to settle).
    public static let rereadEvery = Duration.seconds(4)
    public static let rereadLimit = 30

    /// `gateway_starting:<code>` is still on its way up, unless its deadline passed.
    static func isStarting(_ reason: String?) -> Bool {
        let parts = GatewayUnavailable.parts(reason)
        return parts.state == "gateway_starting" && parts.code != "deadline"
    }
}

/// The reason a 4513 close or an unavailable `session_relay` carries, in the app's words
/// (`docs/errors.md` §7.5, `docs/setup.md` §4.25). Hermes writes it as
/// `gateway_<state>:<code>` or a bare code (`dial_failed`, `profile_unknown`…).
public enum GatewayUnavailable {
    /// The reason after the close's `gateway_unavailable: ` prefix; the whole text when it has
    /// none.
    public static func reason(fromClose text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let prefix = "gateway_unavailable:"
        let reason = trimmed.hasPrefix(prefix) ? String(trimmed.dropFirst(prefix.count)) : trimmed
        let clean = reason.trimmingCharacters(in: .whitespaces)
        return clean.isEmpty ? nil : clean
    }

    /// The `gateway_<state>` half and the code half; a bare code has no state.
    static func parts(_ reason: String?) -> (state: String?, code: String?) {
        guard let reason, !reason.isEmpty else { return (nil, nil) }
        guard let colon = reason.firstIndex(of: ":") else {
            return reason.hasPrefix("gateway_") ? (reason, nil) : (nil, reason)
        }
        return (String(reason[..<colon]), String(reason[reason.index(after: colon)...]))
    }

    /// Hermes gave up waiting on a gateway that may still run: its start deadline passed, the dial
    /// failed or timed out, or its control channel didn't answer. Once it runs again it takes the
    /// next socket; any other reason refuses that one too.
    static func isStall(_ reason: String?) -> Bool {
        let (state, code) = parts(reason)
        switch code {
        case "deadline": return state == "gateway_starting"
        case "control_timeout": return state == "gateway_inaccessible"
        case "dial_failed", "dial_timeout": return state == nil
        default: return false
        }
    }

    enum Kind: Equatable {
        case stopped, updating, tooSlow, otherVersion, profileMissing, refused, notRunning
    }

    static func kind(_ reason: String?) -> Kind {
        let (state, code) = parts(reason)
        switch code {
        case "runtime_exited", "runtime_start_failed": return .stopped
        case "update_paused": return .updating
        case "protocol_mismatch": return .otherVersion
        case "profile_unknown": return .profileMissing
        case "ticket_unavailable", "dial_refused": return .refused
        case "deadline" where state == "gateway_starting": return .tooSlow
        default: break
        }
        return state == "gateway_draining" ? .updating : .notRunning
    }

    /// The 4513 card's Gateway check, failed: "Stopped, couldn't restart".
    public static func checkValue(_ reason: String?) -> String {
        switch kind(reason) {
        case .stopped: String(localized: "Stopped, couldn't restart")
        case .updating: String(localized: "Updating")
        case .tooSlow: String(localized: "Too slow to start")
        case .otherVersion: String(localized: "Different version")
        case .profileMissing: String(localized: "This Bot's profile is missing")
        case .refused: String(localized: "Refused Hermes")
        case .notRunning: String(localized: "Not running")
        }
    }

    /// Setup's Chats on the gateway row, not running.
    public static func rowLine(_ reason: String?) -> String {
        switch kind(reason) {
        case .stopped: String(localized: "Stopped, couldn't restart")
        case .updating: String(localized: "Hermes is updating")
        case .otherVersion: String(localized: "A different version")
        default: String(localized: "The gateway isn't running")
        }
    }
}
