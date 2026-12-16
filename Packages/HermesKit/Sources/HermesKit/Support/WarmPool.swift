import Foundation

/// The chats a window keeps built but hidden beside the one it shows, so going back to one shows
/// it at once, scroll place included, instead of building its transcript again (`docs/chat.md`
/// §3c). It keeps the most recently shown ones up to its capacity and lets go of the rest.
public struct WarmPool<Key: Hashable>: Equatable {
    /// How many hidden entries it keeps besides the shown one.
    public private(set) var capacity: Int
    /// Every kept entry, the shown one included, in the order it joined. A view built from them
    /// keeps each one's identity and place however often the shown one changes.
    public private(set) var keys: [Key] = []
    /// The entry on screen, nil before the first `show(_:)`.
    public private(set) var shown: Key?
    /// The kept entries, least recently shown first.
    private var recency: [Key] = []

    public init(capacity: Int) {
        self.capacity = max(capacity, 0)
    }

    /// The kept entries that aren't on screen, least recently shown first.
    public var hidden: [Key] { recency.filter { $0 != shown } }

    /// Shows `key`, keeping the one it replaces hidden. Returns the entries let go of to stay
    /// within capacity, oldest first.
    @discardableResult
    public mutating func show(_ key: Key) -> [Key] {
        shown = key
        if !keys.contains(key) { keys.append(key) }
        recency.removeAll { $0 == key }
        recency.append(key)
        return trim()
    }

    /// Changes how many hidden entries it keeps. Returns the ones let go of, oldest first.
    @discardableResult
    public mutating func setCapacity(_ capacity: Int) -> [Key] {
        self.capacity = max(capacity, 0)
        return trim()
    }

    /// Lets go of the hidden entries `shouldRemove` names (a deleted chat, one no longer loaded).
    /// The shown one stays. Returns the ones let go of, oldest first.
    @discardableResult
    public mutating func removeHidden(where shouldRemove: (Key) -> Bool) -> [Key] {
        let removed = hidden.filter(shouldRemove)
        drop(removed)
        return removed
    }

    /// Lets go of every hidden entry (a memory warning). Returns them, oldest first.
    @discardableResult
    public mutating func removeHidden() -> [Key] {
        removeHidden { _ in true }
    }

    /// Lets go of everything, the shown entry included (another gateway).
    public mutating func removeAll() {
        keys = []
        recency = []
        shown = nil
    }

    private mutating func trim() -> [Key] {
        let excess = hidden.count - capacity
        guard excess > 0 else { return [] }
        let removed = Array(hidden.prefix(excess))
        drop(removed)
        return removed
    }

    private mutating func drop(_ removed: [Key]) {
        guard !removed.isEmpty else { return }
        let gone = Set(removed)
        keys.removeAll { gone.contains($0) }
        recency.removeAll { gone.contains($0) }
    }
}

extension WarmPool: Sendable where Key: Sendable {}

extension WarmPool {
    /// How many hidden chats a window keeps: one in a regular-width iPad window, and none in a
    /// narrow iPad window, on an iPhone, wide or not, where memory is tightest, or on a Mac, where
    /// hidden chats still lay out with the window on every switch and cost more than a rebuild.
    public static func capacity(isMac: Bool, isPad: Bool, isRegularWidth: Bool) -> Int {
        if isMac { return 0 }
        return isPad && isRegularWidth ? 1 : 0
    }
}
