/// Which of an app's costly objects (the gateways' workspaces) are built and which still wait
/// until something asks for them. The owner does the building, between `ask` and `store`, so a
/// build can read this back without starting another.
public struct LazyBuilds<ID: Hashable, Value> {
    /// What asking for one finds.
    public enum Answer {
        case built(Value)
        /// It was waiting and is the asker's to build now: anyone asking meanwhile finds `none`.
        case build
        /// Unknown, removed, or being built right now.
        case none
    }

    private var values: [ID: Value] = [:]
    private var waiting: Set<ID> = []
    /// The waiting ones stay waiting when everything is asked for, until `release`.
    public private(set) var holdsWaiting = true

    public init() {}

    /// Lists one to build when it's first asked for. False when it's built already.
    @discardableResult
    public mutating func wait(for id: ID) -> Bool {
        guard values[id] == nil else { return false }
        waiting.insert(id)
        return true
    }

    /// Asks for one. A waiting one leaves the waiting set here, before its build starts, so each
    /// is built once at most: one whose build fails isn't tried again.
    public mutating func ask(for id: ID) -> Answer {
        if let value = values[id] { return .built(value) }
        return waiting.remove(id) == nil ? .none : .build
    }

    /// Keeps a built one, or removes one with nil. Either way it no longer waits.
    public mutating func store(_ value: Value?, for id: ID) {
        waiting.remove(id)
        values[id] = value
    }

    /// Stops holding the waiting ones back, and answers which there are to build.
    public mutating func release() -> Set<ID> {
        holdsWaiting = false
        return waiting
    }

    /// The ones built so far.
    public var built: [Value] { Array(values.values) }

    /// Every one, built or waiting.
    public var ids: [ID] { Array(values.keys) + Array(waiting) }

    public var isEmpty: Bool { values.isEmpty && waiting.isEmpty }
}

extension LazyBuilds.Answer: Equatable where Value: Equatable {}
