import Synchronization

/// Something read off the main thread, started before anyone needs it. Whoever needs it takes
/// `contents` right away when the read is already done, else waits for `value`.
public final class EarlyRead<Contents: Sendable>: Sendable {
    private let task: Task<Contents, Never>
    private let landed: Landed

    public init(_ read: @escaping @Sendable () async -> Contents) {
        let landed = Landed()
        self.landed = landed
        task = Task.detached(priority: .userInitiated) {
            let contents = await read()
            landed.contents.withLock { $0 = contents }
            return contents
        }
    }

    /// The contents once read; nil while the read is still going.
    public var contents: Contents? { landed.contents.withLock { $0 } }

    /// The contents, waiting for the read when it's still going.
    public var value: Contents {
        get async { await task.value }
    }

    private final class Landed: Sendable {
        let contents = Mutex<Contents?>(nil)
    }
}
