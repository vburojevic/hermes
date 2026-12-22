import Foundation
import Testing
@testable import HermesKit

@Suite("Kept queues read before the app asks for them")
struct PreloadedReadsTests {
    @Test func aReadIsHandedOutOnce() {
        var reads = PreloadedReads<[Int]>()
        reads.offer(["Outbox/a": [1, 2], "FollowUpQueues/a": []])
        #expect(reads.take("Outbox/a") == [1, 2])
        #expect(reads.take("Outbox/a") == nil)
        // An empty folder is an answer too: the app reads no disk for it.
        #expect(reads.take("FollowUpQueues/a") == [])
        #expect(reads.isEmpty)
    }

    @Test func aWriteMakesTheReadOutOfDate() {
        var reads = PreloadedReads<[Int]>()
        reads.offer(["Outbox/a": [1]])
        reads.wrote("Outbox/a")
        #expect(reads.take("Outbox/a") == nil)
    }

    @Test func aPathWrittenBeforeTheReadArrivedIsLeftOut() {
        // The read may have started before the write, or found the disk before a queued write landed.
        var reads = PreloadedReads<[Int]>()
        reads.wrote("Outbox/a")
        reads.offer(["Outbox/a": [1], "Outbox/b": [2]])
        #expect(reads.take("Outbox/a") == nil)
        #expect(reads.take("Outbox/b") == [2])
    }

    @Test func unaskedReadsAreDropped() {
        var reads = PreloadedReads<[Int]>()
        reads.offer(["Outbox/a": [1], "Outbox/b": [2]])
        reads.drop(["Outbox/a", "Outbox/b"])
        #expect(reads.isEmpty)
    }

    @Test func aKeyNeverLeavesItsFolder() {
        #expect(StoredQueueFolder.path(for: "20261023_101500_abc123", in: "Outbox") == "Outbox/20261023_101500_abc123")
        #expect(StoredQueueFolder.path(for: "bot:Ada/../x", in: "FollowUpQueues") == "FollowUpQueues/bot_Ada____x")
        #expect(StoredQueueFolder.path(for: "waiting-1", in: "Outbox") == "Outbox/waiting-1")
    }
}
