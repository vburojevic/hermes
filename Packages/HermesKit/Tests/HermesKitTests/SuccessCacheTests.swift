import HermesKit
import Testing

@MainActor
private final class MakeCalls {
    var count = 0
}

@MainActor
struct SuccessCacheTests {
    @Test func aFailedAttemptIsForgottenSoTheNextCallTriesAgain() async {
        let cache = SuccessCache<Int>()
        let attempts = MakeCalls()
        let make: @MainActor @Sendable () async -> Int? = {
            attempts.count += 1
            return attempts.count == 1 ? nil : 7
        }

        #expect(await cache.value(make) == nil)
        #expect(await cache.value(make) == 7)
        #expect(attempts.count == 2)
    }

    @Test func aMadeValueIsKeptAndNotMadeAgain() async {
        let cache = SuccessCache<Int>()
        let attempts = MakeCalls()
        let make: @MainActor @Sendable () async -> Int? = {
            attempts.count += 1
            return attempts.count
        }

        #expect(await cache.value(make) == 1)
        #expect(await cache.value(make) == 1)
        #expect(await cache.value(make) == 1)
        #expect(attempts.count == 1)
    }

    @Test func callersWhoAskDuringAnAttemptShareIt() async {
        let cache = SuccessCache<Int>()
        let attempts = MakeCalls()
        let (started, attemptStarted) = AsyncStream<Void>.makeStream()
        let (joined, secondAsked) = AsyncStream<Void>.makeStream()
        let (results, release) = AsyncStream<Int?>.makeStream()
        defer {
            attemptStarted.finish()
            secondAsked.finish()
            release.finish()
        }
        // Only the first attempt waits to be released: a second one, which sharing should never
        // start, answers at once, so a regression fails the checks below instead of hanging.
        let make: @MainActor @Sendable () async -> Int? = {
            attempts.count += 1
            guard attempts.count == 1 else { return 5 }
            attemptStarted.yield()
            for await result in results { return result }
            return nil
        }

        let first = Task { await cache.value(make) }
        for await _ in started { break }

        // The second caller signals, then asks without suspending in between, so by the time this
        // test runs again it is waiting on the first caller's attempt.
        let second = Task {
            secondAsked.yield()
            return await cache.value(make)
        }
        for await _ in joined { break }
        #expect(attempts.count == 1)

        // The shared attempt fails: the caller that joined sees it, and can try again at once.
        release.yield(nil)
        #expect(await second.value == nil)
        #expect(attempts.count == 1)
        #expect(await cache.value(make) == 5)
        #expect(attempts.count == 2)
        #expect(await first.value == nil)
    }
}
