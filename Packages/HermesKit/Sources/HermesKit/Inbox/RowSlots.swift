/// The per-row boxes a chat list's rows follow one at a time (`docs/inbox.md` §2): a row reads
/// only its own box, so news for one chat, or picking another, redraws that row and not the list.
/// Boxes are made the first time a row asks, go when their row leaves the lists, and a value is
/// written into a box only when it changes, since an observed box redraws its row on every write.
public struct RowSlots<Key: Hashable, Slot: AnyObject> {
    private var slots: [Key: Slot] = [:]

    public init() {}

    public var count: Int { slots.count }

    /// The rows that have a box.
    public var keys: Dictionary<Key, Slot>.Keys { slots.keys }

    /// The box for `key`, if a row has asked for one.
    public subscript(key: Key) -> Slot? { slots[key] }

    /// The box for `key`, made with `make` the first time.
    public mutating func slot(for key: Key, make: () -> Slot) -> Slot {
        if let slot = slots[key] { return slot }
        let slot = make()
        slots[key] = slot
        return slot
    }

    /// Drops the boxes of rows that left the lists. `holding` keeps one that still has something
    /// to show (a turn running in a chat that left, the selected row).
    public mutating func prune(keeping keys: Set<Key>, holding: (Key, Slot) -> Bool = { _, _ in false }) {
        let kept = slots.filter { keys.contains($0.key) || holding($0.key, $0.value) }
        if kept.count != slots.count { slots = kept }
    }

    /// Whether lists this long are worth pruning: a short one never pays for working out which
    /// rows left.
    public static func needsPruning(counts: [Int], loose: Int) -> Bool {
        counts.contains { $0 > loose }
    }

    /// Writes `value(key)` into each key's box where it differs, and answers the keys that
    /// changed. Rows without a box read the value when they make one.
    @discardableResult
    public func update<Value: Equatable>(_ field: ReferenceWritableKeyPath<Slot, Value>, for keys: some Sequence<Key>,
                                         to value: (Key) -> Value) -> [Key] {
        var changed: [Key] = []
        for key in keys {
            guard let slot = slots[key] else { continue }
            let new = value(key)
            guard slot[keyPath: field] != new else { continue }
            slot[keyPath: field] = new
            changed.append(key)
        }
        return changed
    }

    /// Moves a flag only one row has at a time (the open chat, the selection) from `old`'s box to
    /// `new`'s: two rows hear about it, and none when nothing moved.
    public func move(_ flag: ReferenceWritableKeyPath<Slot, Bool>, from old: Key?, to new: Key?) {
        guard old != new else { return }
        if let old, let slot = slots[old], slot[keyPath: flag] { slot[keyPath: flag] = false }
        if let new, let slot = slots[new], !slot[keyPath: flag] { slot[keyPath: flag] = true }
    }
}
