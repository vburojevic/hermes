import Foundation

public extension Result where Failure == any Error {
    /// `body`'s value, or the error it threw, as one value.
    ///
    /// Use this instead of returning from both a `do` that awaits and its `catch` inside an async
    /// closure. Swift 6.4.2 (Xcode 27.2) miscompiles that shape at -O when the closure is a task's
    /// body (a task group's child, a `Task`) and returns a tuple: LLVM's dead-store elimination
    /// runs on the coroutine before it is split and drops the `do` path's store of the tuple's
    /// first element into the task's result (swiftlang/swift#92698). The group or `Task.value`
    /// then reads memory nobody wrote, which crashed the Mac app opening Skills. Optional and
    /// `Result` values, closures awaited directly and named async functions came out right in a
    /// standalone test, but the fix is still open, so every such closure builds its value first
    /// and returns it once, which keeps the store.
    nonisolated(nonsending) static func awaiting(_ body: () async throws -> Success) async -> Self {
        let result: Self
        do { result = .success(try await body()) } catch { result = .failure(error) }
        return result
    }
}
