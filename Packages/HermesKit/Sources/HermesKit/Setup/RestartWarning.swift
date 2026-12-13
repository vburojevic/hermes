import Foundation

/// What the app says before it restarts a gateway that's running replies
/// (`alertRestartRunning`, `docs/plugins.md` §2): Hermes never refuses a restart, and gives
/// running replies only its drain time (`restart_drain_timeout`) before it stops them.
public struct RestartWarning: Hashable, Sendable {
    /// Replies running on the gateway (`/api/status` `active_agents`).
    public var running: Int
    /// The gateway's name.
    public var host: String

    /// Nil when nothing is running: the restart goes ahead without asking.
    public init?(running: Int, host: String) {
        guard running > 0 else { return nil }
        self.running = running
        self.host = host
    }

    public var title: String { String(localized: "Restart the gateway?") }

    public var message: String {
        let replies = running == 1
            ? String(localized: "1 reply is running on \(host).")
            : String(localized: "\(running) replies are running on \(host).")
        return replies + " " + String(localized: "They get a short time to finish, then stop. Your chats stay.")
    }

    /// How long the app waits for a fresh `active_agents` before it goes by the last one it read.
    public static let readTimeout = Duration.seconds(3)
}
