import Foundation

/// How the chats a previous run left on the device join a gateway's workspace. They can land
/// after the first frame, so whatever the workspace got meanwhile is newer and stays.
public enum SavedChatsMerge {
    /// The chat list as it's shown from the device's copy.
    public struct List: Equatable, Sendable {
        public let sessions: [HermesSession]
        /// Where the gateway's next page starts: it counts every saved row, the ones left out of
        /// `sessions` too.
        public let nextOffset: Int
    }

    /// Whether a copy that landed late still belongs to the workspace: not once the gateway's
    /// address was edited while it was read.
    public static func applies(readFor endpoint: URL, now current: URL) -> Bool {
        endpoint == current
    }

    /// The saved list to show, or nil when there is none, or when the gateway's own list is in or
    /// a chat is listed already: the saved one is out of date then, and stays out.
    public static func list(_ saved: [HermesSession]?, hasFetched: Bool, current: [HermesSession]) -> List? {
        guard let saved, !hasFetched, current.isEmpty else { return nil }
        return List(sessions: ScheduledRuns.kept(saved), nextOffset: saved.count)
    }

    /// The saved waiting chats that join the current ones, in their order. A chat already listed
    /// was started or changed in this run and saved over the copy, so that one stays.
    public static func joining(_ saved: [WaitingChat], current: [WaitingChat]) -> [WaitingChat] {
        let listed = Set(current.map(\.key))
        return saved.filter { !listed.contains($0.key) }
    }
}
