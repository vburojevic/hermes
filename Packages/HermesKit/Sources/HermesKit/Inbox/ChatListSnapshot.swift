import Foundation

/// The chat list a device keeps between launches, one file per gateway
/// (`docs/connecting-and-voice.md` §8): the newest page of `GET /api/sessions` rows as they came.
/// A launch reads it before the first frame (about a millisecond for 200 rows), so the sidebar
/// opens on its chats rather than filling them in, animated, a moment later.
public enum ChatListSnapshot {
    /// The rows kept: the newest page, as far as a sidebar shows before scrolling for more.
    public static let maxRows = 200

    /// The rows a list lays out with the window's first frame: a tall Mac sidebar's screenful,
    /// with room to spare. Laying out all 200 with the window held it back about half a second,
    /// 40 hold it back about 0.14 s.
    public static let firstFrameRows = 40

    /// The rows a list adds each time the person scrolls near the end of those listed. A Mac list
    /// measures every row it lists, on screen or not, so listing all 200 at once, as the first
    /// frame passed or a gateway switch rebuilt the list, held the window up about half a second.
    public static let growthRows = 40

    /// How near the end of the listed rows a row coming on screen lists more: far enough ahead
    /// that a scroll doesn't reach the end before the next rows are there.
    public static let growthMargin = 10

    /// The listed-row limit once the row at `index` has come on screen: `growthRows` more when
    /// it's among the last `growthMargin` of the `limit` listed, otherwise unchanged. A list
    /// already showing all its `total` rows has none to add, so its limit stays: raising it only
    /// redrew every row.
    public static func limit(afterShowing index: Int, listed limit: Int, of total: Int) -> Int {
        guard limit < total, index >= limit - growthMargin else { return limit }
        let (grown, overflow) = limit.addingReportingOverflow(growthRows)
        return overflow ? .max : grown
    }

    /// The file's contents for these chats, newest first as given, cut to `maxRows`; nil for none.
    public static func encode(_ sessions: [HermesSession]) -> Data? {
        guard !sessions.isEmpty else { return nil }
        return try? JSONEncoder().encode(Array(sessions.prefix(maxRows)))
    }

    /// The chats kept in the file at `url`; nil when there's no file or it can't be read, so a
    /// launch falls back to waiting for the gateway.
    public static func read(_ url: URL) -> [HermesSession]? {
        guard let data = try? Data(contentsOf: url),
              let sessions = try? JSONDecoder().decode([HermesSession].self, from: data),
              !sessions.isEmpty else { return nil }
        return sessions
    }
}
