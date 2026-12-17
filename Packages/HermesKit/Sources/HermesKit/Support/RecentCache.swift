import Foundation

/// One value worked out from its inputs, kept until they change. A view that reads the whole chat
/// on every update (each streamed word, each scroll) works it out again only when its key does
/// (`docs/chat.md` §3c.10).
public struct Memo<Key: Equatable, Value> {
    private var stored: (key: Key, value: Value)?

    public init() {}

    /// The value for `key`: the kept one when the key is the same as last time, else `make()`'s,
    /// which is kept in its place.
    public mutating func value(for key: Key, _ make: () -> Value) -> Value {
        if let stored, stored.key == key { return stored.value }
        let value = make()
        stored = (key, value)
        return value
    }
}

/// Values worked out from their keys, the most recently used ones kept up to a capacity. Drawn
/// content (a formula, a diagram, a picture) is worked out once per source rather than on every
/// redraw of the message it's in, and a long chat doesn't keep every one it ever showed.
public struct RecentCache<Key: Hashable, Value> {
    /// How many values it keeps.
    public let capacity: Int
    private var values: [Key: Value] = [:]
    /// The kept keys, least recently used first.
    private var recency: [Key] = []

    public init(capacity: Int) {
        self.capacity = max(capacity, 1)
    }

    public var count: Int { values.count }

    /// The kept value for `key`, which becomes the most recently used.
    public mutating func value(for key: Key) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    /// The value for `key`, worked out with `make()` and kept when it isn't there yet.
    public mutating func value(for key: Key, _ make: () -> Value) -> Value {
        if let value = value(for: key) { return value }
        let value = make()
        insert(value, for: key)
        return value
    }

    /// Keeps `value` for `key` as the most recently used, letting go of the least recently used
    /// one past capacity.
    public mutating func insert(_ value: Value, for key: Key) {
        if values.updateValue(value, forKey: key) == nil {
            recency.append(key)
            if recency.count > capacity { values[recency.removeFirst()] = nil }
        } else {
            touch(key)
        }
    }

    /// Lets go of the value for `key`, when it's kept.
    public mutating func removeValue(for key: Key) {
        guard values.removeValue(forKey: key) != nil, let index = recency.firstIndex(of: key) else { return }
        recency.remove(at: index)
    }

    private mutating func touch(_ key: Key) {
        guard recency.last != key, let index = recency.firstIndex(of: key) else { return }
        recency.remove(at: index)
        recency.append(key)
    }
}
