import Foundation

/// The order a chat's replies are parsed ahead in (`docs/chat.md` §3c.10): the ones nearest the
/// end first, newest first, because that's where a chat opens. The chat waits only for those;
/// the rest are parsed after it shows.
public enum PrewarmOrder {
    /// How many replies a chat waits for before it shows.
    public static let awaited = 8

    /// `texts` (oldest first) split into the newest `count`, newest first, and the rest, also
    /// newest first.
    public static func split<T>(_ texts: [T], first count: Int = awaited) -> (now: [T], later: [T]) {
        let newestFirst = Array(texts.reversed())
        let cut = min(max(count, 0), newestFirst.count)
        return (Array(newestFirst[..<cut]), Array(newestFirst[cut...]))
    }
}
