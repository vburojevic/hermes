import Testing
@testable import HermesKit

/// Coming back to the app (`docs/architecture.md`, Keeping it fast): a return flushes the
/// connections, then fetches and catches up once, however many activations arrive meanwhile.
@Suite("Activation ledger")
struct ActivationLedgerTests {
    @Test func aPlainActivationResumesAtOnce() {
        var ledger = ActivationLedger()
        let plan = ledger.activate(returning: false)
        #expect(plan == .resume)
    }

    @Test func aReturnCatchesUpOnceItsFlushEnds() {
        var ledger = ActivationLedger()
        guard case .recycle(let ticket) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        let catchesUp = ledger.flushed(ticket)
        #expect(catchesUp)
        let catchesUpTwice = ledger.flushed(ticket)
        #expect(!catchesUpTwice)
        let next = ledger.activate(returning: false)
        #expect(next == .resume)
    }

    @Test func aPlainActivationBeforeTheFlushEndsStillCatchesUp() {
        var ledger = ActivationLedger()
        guard case .recycle(let ticket) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        // A second window, or an inactive-to-active blip, while the flush is on its way.
        let secondWindow = ledger.activate(returning: false)
        #expect(secondWindow == .join)
        let blip = ledger.activate(returning: false)
        #expect(blip == .join)
        let catchesUp = ledger.flushed(ticket)
        #expect(catchesUp)
    }

    @Test func leavingMakesTheWaitingReturnGiveUp() {
        var ledger = ActivationLedger()
        guard case .recycle(let ticket) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        ledger.leave()
        let catchesUp = ledger.flushed(ticket)
        #expect(!catchesUp)
        let next = ledger.activate(returning: false)
        #expect(next == .resume)
    }

    @Test func aNewerReturnTakesOver() {
        var ledger = ActivationLedger()
        guard case .recycle(let first) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        guard case .recycle(let second) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        let firstCatchesUp = ledger.flushed(first)
        #expect(!firstCatchesUp)
        let secondCatchesUp = ledger.flushed(second)
        #expect(secondCatchesUp)
    }

    @Test func aReturnAfterLeavingStartsItsOwnFlush() {
        var ledger = ActivationLedger()
        guard case .recycle(let first) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        ledger.leave()
        guard case .recycle(let second) = ledger.activate(returning: true) else {
            Issue.record("a return should flush first")
            return
        }
        #expect(first != second)
        let firstCatchesUp = ledger.flushed(first)
        #expect(!firstCatchesUp)
        let secondCatchesUp = ledger.flushed(second)
        #expect(secondCatchesUp)
    }
}
