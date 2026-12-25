/// Values kept by id (a gateway's widget view state) whose saved copy is read in the background
/// after launch. What this run changes or forgets before that read lands is newer than the saved
/// copy, so it wins.
public struct SavedValues<Value: Equatable> {
    /// What taking the saved copy in did.
    public enum Restored: Equatable, Sendable {
        /// The values are as they were.
        case unchanged
        /// The values are as they were, but the saved copy holds some this run changed or forgot,
        /// so it's out of date, or it must be saved again anyway: only a save is due.
        case needsSave
        /// Saved values joined. `needsSave` when this run had changes of its own, so the saved
        /// copy is out of date, or when it must be saved again anyway.
        case changed(needsSave: Bool)
    }

    public private(set) var values: [String: Value] = [:]
    /// The saved copy is still being read.
    private var awaitsSaved = true
    /// Forgotten before the saved copy was read, so they don't come back with it.
    private var forgottenEarly: Set<String> = []

    public init() {}

    public subscript(id: String) -> Value? { values[id] }

    /// Keeps a value. False when it's the one already kept.
    public mutating func update(_ id: String, to value: Value) -> Bool {
        guard values[id] != value else { return false }
        values[id] = value
        return true
    }

    /// Forgets values, and answers the ids that had one.
    public mutating func forget(_ ids: some Sequence<String>) -> [String] {
        let ids = Array(ids)
        if awaitsSaved { forgottenEarly.formUnion(ids) }
        return ids.filter { values.removeValue(forKey: $0) != nil }
    }

    /// Takes the saved copy in, once: whatever this run changed or forgot meanwhile stays so.
    /// `mustSave` when the copy was read from an older build's file, which goes only once the
    /// values are saved in the new one: a save is due even if this run changed nothing.
    public mutating func restore(_ saved: [String: Value], mustSave: Bool = false) -> Restored {
        guard awaitsSaved else { return .unchanged }
        awaitsSaved = false
        let earlier = values
        let restored = saved.filter { !forgottenEarly.contains($0.key) }.merging(earlier) { _, current in current }
        forgottenEarly = []
        guard restored != earlier else {
            // Forgetting something not read yet saves nothing itself, so it's saved from here.
            let outdated = saved.contains { restored[$0.key] != $0.value }
            return mustSave || outdated ? .needsSave : .unchanged
        }
        values = restored
        return .changed(needsSave: mustSave || !earlier.isEmpty || restored.count != saved.count)
    }

    /// The owner is going away: a saved copy that lands later is left out.
    public mutating func stopAwaitingSaved() {
        awaitsSaved = false
    }
}
