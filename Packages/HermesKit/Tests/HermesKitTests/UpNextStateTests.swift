import Foundation
import Testing
@testable import HermesKit

/// What Up Next and the chat show for a message (`docs/follow-ups.md` §4, `docs/chat.md` §4c,
/// §4d): why a row is there, what the tray waits for, a steer Hermes holds while it compacts, a
/// refusal that is never a red error, and what else Stop ended.
@Suite("Up Next and the chat's states")
struct UpNextStateTests {
    // MARK: Why a steer goes next instead (`SendsNextReason`)

    @Test func aSteerSaysWhyItGoesNext() {
        let refusedWhileBuilding = GatewayRPCError(code: 4010, message: "agent does not support steer")
        #expect(SendsNextReason.steer(error: refusedWhileBuilding, turnRunning: true, waitingForApproval: false, attached: true) == .turnStarting)
        #expect(SendsNextReason.steer(error: nil, turnRunning: false, waitingForApproval: false, attached: true) == .turnEnded)
        // Hermes answered `rejected`: its session isn't running any more.
        #expect(SendsNextReason.steer(error: nil, turnRunning: true, waitingForApproval: false, attached: true) == .turnEnded)
        let notAccepting = HermesError.server(status: 409, code: "run_not_accepting_steer", message: "Run is not currently accepting steer input: run_1")
        #expect(SendsNextReason.steer(error: notAccepting, turnRunning: true, waitingForApproval: true, attached: true) == .waitsOnApproval)
        #expect(SendsNextReason.steer(error: notAccepting, turnRunning: true, waitingForApproval: false, runQueued: true, attached: true) == .runQueued)
        // The chat never came back while it waited.
        #expect(SendsNextReason.steer(error: nil, turnRunning: true, waitingForApproval: false, attached: false) == .notBack)
        #expect(SendsNextReason.steer(error: GatewaySocket.Failure.notConnected, turnRunning: true, waitingForApproval: false, attached: true) == .notBack)
    }

    @Test func aSteerTheRunningTurnRefusedNeverReadsAsFinished() {
        // A 409 that came before the turn showed its approval, or with no reason the app can see.
        let notAccepting = HermesError.server(status: 409, code: "run_not_accepting_steer", message: "Run is not currently accepting steer input: run_1")
        #expect(SendsNextReason.steer(error: notAccepting, turnRunning: true, waitingForApproval: false, attached: true) == .turnBusy)
        #expect(UpNextNote.sendsNextInstead(.turnBusy).line(gateway: "Studio Mac")?.contains("finished") == false)
        #expect(SendsNextReason.steer(error: GatewaySocket.Failure.closed("gone"), turnRunning: true, waitingForApproval: false, attached: true) == .turnBusy)
    }

    @Test func eachRowNoteIsPlainWords() {
        #expect(UpNextNote.sendsNextInstead(.turnEnded).line(gateway: "Studio Mac") == "Hermes finished before reading it, so it sends next.")
        #expect(UpNextNote.sendsNextInstead(.notBack).line(gateway: "Studio Mac") == "Couldn't reach Studio Mac in time, so it sends next.")
        #expect(UpNextNote.clearedByStop.line(gateway: "Studio Mac") == "Stop cleared it from Studio Mac's queue before it ran.")
        #expect(UpNextNote.mayHaveArrived.line(gateway: "Studio Mac")?.contains("Check the chat") == true)
    }

    @Test func aRefusalTheQueueWaitsOutLeavesItsWordsToTheTray() {
        let busy = SendRefusal(reason: .ownerBusy(imageRemoved: false), message: "The gateway is running a turn in this chat.")
        #expect(UpNextNote.refused(busy).line(gateway: "Studio Mac") == nil)
        // Only the gateway settles it: the banner has Hermes's sentence, the row says it briefly.
        let unresolved = SendRefusal(reason: .gatewayWorkUnresolved, message: "Session s has outcome-unknown work in the gateway's durable queue.")
        #expect(UpNextNote.refused(unresolved).line(gateway: "Studio Mac") == "Not sent: only the gateway can settle this chat.")
    }

    @Test func aRowsReasonIsKeptAcrossARelaunchButARefusalIsAskedAgain() {
        for note in [UpNextNote.clearedByStop, .mayHaveArrived, .sendsNextInstead(.waitsOnApproval), .sendsNextInstead(.noBackground)] {
            #expect(UpNextNote(storedKey: note.storedKey) == note)
        }
        let refusal = SendRefusal(reason: .other, message: "Hermes could not safely reserve this session. Try again.")
        #expect(UpNextNote.refused(refusal).storedKey == nil)
        #expect(UpNextNote(storedKey: nil) == nil)
        #expect(UpNextNote(storedKey: "next.someday") == nil)
    }

    // MARK: What the tray waits for (`UpNextWait`)

    private func wait(editing: Bool = false, paused: Bool = false, forChat: Bool = false, turn: Bool = false,
                      reachable: Bool = true, onGateway: Bool = false, allHeld: Bool = false) -> UpNextWait {
        UpNextWait.of(isEditing: editing, paused: paused, waitsForChat: forChat, turnHoldsChat: turn,
                      reachable: reachable, heldOnGateway: onGateway, allHeld: allHeld)
    }

    @Test func theTraySaysWhenThisReplyIsDoneOnlyWhileOneRuns() {
        #expect(wait(turn: true) == .reply)
        // Nothing runs (a relaunch, an idle reconnect, after Stop): Send sends the first.
        #expect(wait() == .sendSendsFirst)
        #expect(wait(reachable: false) == .gatewayAway)
        #expect(wait(turn: true, reachable: false) == .gatewayAway)
    }

    @Test func messagesThatOnlyGoWithASendNeverSitUnderSendsWhenDone() {
        // A durable-queue refusal or a Stop give-back: held, nothing running.
        #expect(wait(allHeld: true) == .sendSendsFirst)
        #expect(wait(turn: true, allHeld: true) == .yourSend)
        #expect(wait(reachable: false, allHeld: true) == .sendSendsFirst)
    }

    @Test func aHeldChatAndTheGatewaysQueueSayWhatTheyWaitFor() {
        #expect(wait(forChat: true, turn: true) == .chat)
        #expect(wait(onGateway: true) == .gatewayTurn)
        #expect(wait(turn: true, onGateway: true) == .reply)
        #expect(wait(editing: true, forChat: true) == .editing)
    }

    @Test func aQueueStopPausedSaysSoWhateverElseHoldsIt() {
        #expect(wait(paused: true) == .paused)
        // Still stopping, away, or every message held: it's paused until Resume or a Send.
        #expect(wait(paused: true, turn: true) == .paused)
        #expect(wait(paused: true, reachable: false) == .paused)
        #expect(wait(paused: true, allHeld: true) == .paused)
        // An edit begun before Stop keeps the header to "Up next" until it ends.
        #expect(wait(editing: true, paused: true) == .editing)
    }

    // MARK: Edit and Remove on a row (§4b, §4c)

    private struct Item: Identifiable, Equatable {
        var id: String
        var text: String
        var isHeld = false

        init(_ id: String, _ text: String? = nil, held: Bool = false) {
            self.id = id
            self.text = text ?? id
            self.isHeld = held
        }
    }

    private let idle = UpNext.Chat(turnHoldsChat: false, reachable: true)

    @Test func everyRowTheAppCanChangeHasEditAndRemove() {
        #expect(UpNextRowActions.of(beingEdited: false, paused: false) == .all)
        // The row in the field says Editing and offers nothing until the edit ends.
        #expect(UpNextRowActions.of(beingEdited: true, paused: false) == .none)
    }

    @Test func aPausedRowOffersRemoveOnly() {
        let paused = UpNextRowActions.of(beingEdited: false, paused: true)
        #expect(paused.remove)
        #expect(!paused.edit)
        #expect(!paused.reorder)
        #expect(!paused.sendNow)
        // An edit begun before Stop stays an edit.
        #expect(UpNextRowActions.of(beingEdited: true, paused: true) == .none)
    }

    @Test func theMessageBeingEditedNeverSendsTheNextOneDoes() {
        let queue = [Item("one"), Item("two"), Item("three")]
        #expect(UpNext.next(in: queue, chat: idle, isHeld: \.isHeld, isEditing: { $0.id == "one" }) == Item("two"))
        #expect(UpNext.next(in: [Item("one")], chat: idle, isHeld: \.isHeld, isEditing: { $0.id == "one" }) == nil)
        // Held messages still wait for a Send behind it.
        let held = [Item("one"), Item("two", held: true), Item("three")]
        #expect(UpNext.next(in: held, chat: idle, isHeld: \.isHeld, isEditing: { $0.id == "one" }) == Item("three"))
    }

    @Test func sendSavesAnEditInItsOwnPlace() {
        let queue = [Item("one"), Item("two"), Item("three")]
        let saved = UpNext.saving(Item("two", "two, changed"), in: queue)
        #expect(saved.map(\.text) == ["one", "two, changed", "three"])
        // Messages that arrived during the edit keep their places; the edit keeps its own.
        let grown = [Item("new")] + queue + [Item("last")]
        #expect(UpNext.saving(Item("two", "edited"), in: grown).map(\.text) == ["new", "one", "edited", "three", "last"])
    }

    @Test func anEditWhoseRowLeftMeanwhileGoesLastNotLost() {
        let saved = UpNext.saving(Item("two", "edited"), in: [Item("one")])
        #expect(saved.map(\.text) == ["one", "edited"])
    }

    @Test func removeLeavesUndoThatPutsItBackInPlace() throws {
        var queue = [Item("one"), Item("two"), Item("three")]
        let removal = try #require(UpNextRemoval.remove("two", from: &queue))
        #expect(queue.map(\.id) == ["one", "three"])
        #expect(removal.index == 1)
        #expect(removal.holds(in: queue))
        #expect(removal.undo(in: &queue))
        #expect(queue.map(\.id) == ["one", "two", "three"])
    }

    @Test func removingTheLastMessageStillOffersUndo() throws {
        var queue = [Item("only")]
        let removal = try #require(UpNextRemoval.remove("only", from: &queue))
        #expect(queue.isEmpty)
        #expect(removal.holds(in: queue))
        #expect(removal.undo(in: &queue))
        #expect(queue == [Item("only")])
    }

    @Test func aMessageThatAlreadyStartedSendingCantBeRemoved() {
        // The queue sent it a moment before the tap landed: nothing to remove, nothing to undo.
        var queue = [Item("two")]
        #expect(UpNextRemoval.remove("one", from: &queue) == nil)
        #expect(queue == [Item("two")])
    }

    @Test func undoEndsWithTheNextChangeToTheQueue() throws {
        var queue = [Item("one"), Item("two"), Item("three")]
        let removal = try #require(UpNextRemoval.remove("two", from: &queue))
        // The first message sent as the turn ended: putting "two" back now would reorder what went.
        var sent = queue
        sent.removeFirst()
        #expect(!removal.holds(in: sent))
        #expect(!removal.undo(in: &sent))
        #expect(sent.map(\.id) == ["three"])
        // A message added, or one changed, ends it too.
        var added = queue + [Item("four")]
        #expect(!removal.undo(in: &added))
        var changed = queue
        changed[0].isHeld = true
        #expect(!removal.holds(in: changed))
    }

    @Test func undoPutsTheMessageBackOnce() throws {
        var queue = [Item("one"), Item("two")]
        let removal = try #require(UpNextRemoval.remove("one", from: &queue))
        #expect(removal.undo(in: &queue))
        #expect(!removal.undo(in: &queue))
        #expect(queue.map(\.id) == ["one", "two"])
    }

    @Test func resumeSendsTheFirstOnceTheStoppedTurnHasEnded() {
        let queue = [Item("one"), Item("two")]
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .send(Item("one")))
        // Still stopping: the same rule runs again once the turn ends.
        #expect(UpNext.resume(queue, turnHoldsChat: true, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .whenTurnEnds)
        // Never the message being edited.
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { $0.id == "one" }) == .send(Item("two")))
        #expect(UpNext.resume([Item("one")], turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { $0.id == "one" }) == .lift)
    }

    @Test func resumeSendsAHeldFirstMessageWhetherOrNotTheTurnHadEnded() {
        // Stop puts what it cleared from the gateway's queue back first, as Not sent. Resume is
        // the person's Send, so it sends that one, where the queue's own drain would skip it.
        let queue = [Item("cleared", held: true), Item("two")]
        #expect(UpNext.next(in: queue, chat: idle, isHeld: \.isHeld) == Item("two"))
        // Tapped after the turn ended.
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .send(Item("cleared", held: true)))
        // Tapped while it was stopping: it waits, then the same call at the turn's end sends it.
        #expect(UpNext.resume(queue, turnHoldsChat: true, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .whenTurnEnds)
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: false,
                              isEditing: { _ in false }) == .send(Item("cleared", held: true)))
    }

    @Test func resumeOnlyLiftsThePauseWhenNothingCanGoNow() {
        let queue = [Item("one")]
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: false, waitsForChat: false,
                              isEditing: { _ in false }) == .lift)
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: true,
                              isEditing: { _ in false }) == .lift)
        // The chat is being archived: the queue goes in the new one, no longer paused.
        #expect(UpNext.resume(queue, turnHoldsChat: false, reachable: true, waitsForChat: false, isStartingFresh: true,
                              isEditing: { _ in false }) == .lift)
    }

    @Test func rowsBehindARemovedMessageKeepTheirNumbersUntilItFoldsAway() {
        // The gateway holds one: the app's rows start at 2.
        #expect(UpNext.number(at: 0, gatewayHeld: 1) == 2)
        // Message 2 of three was removed: its place reads "Message 2 removed", the last stays 3.
        #expect(UpNext.number(at: 0, gatewayHeld: 0, removedAt: 1) == 1)
        #expect(UpNext.number(at: 1, gatewayHeld: 0, removedAt: 1) == 3)
        // Once it folds away the numbers close up.
        #expect(UpNext.number(at: 1, gatewayHeld: 0) == 2)
    }

    // MARK: Compaction

    @Test func aSteerHermesTakesWhileItCompactsWaitsInItsQueue() {
        let queued = JSONValue.object(["status": .string("queued")])
        #expect(SteerOutcome.steer(result: queued, error: nil, compacting: true) == .heldByHermes)
        #expect(SteerOutcome.steer(result: queued, error: nil, compacting: false) == .accepted)
    }

    @Test func aTurnKnowsWhileHermesCompacts() {
        let compacting = GatewayEvent(type: "status.update", sessionID: "s", seq: 1, payload: .object(["kind": .string("compacting"), "text": .string("Summarizing…")]))
        let events = GatewayTurnDecoder.decode(compacting).map(\.event)
        #expect(events == [.status("Summarizing…"), .compacting(true)])
        var turn = LiveTurn(id: "t", sessionID: "s")
        for event in events { turn.apply(SequencedTurnEvent(seq: nil, event: event)) }
        #expect(turn.isCompacting)
        turn.apply(SequencedTurnEvent(seq: nil, event: .textDelta("Done.")))
        #expect(!turn.isCompacting)
    }

    @Test func compactionEndsWithHermessCompactedLine() {
        let done = GatewayEvent(type: "status.update", sessionID: "s", seq: 2,
                                payload: .object(["kind": .string("compacted"), "text": .string("✓ Context compaction complete — continuing turn...")]))
        #expect(GatewayTurnDecoder.decode(done).map(\.event) == [.compacting(false)])
        var turn = LiveTurn(id: "t", sessionID: "s")
        turn.apply(SequencedTurnEvent(seq: nil, event: .compacting(true)))
        turn.apply(SequencedTurnEvent(seq: nil, event: .reasoning("Now the deletes.", replacing: false)))
        #expect(!turn.isCompacting)
    }

    // MARK: Refusals and Stop

    @Test func aRefusalIsNeverARedError() {
        #expect(HermesError.refused("Hermes could not safely reserve this session. Try again.").isRefusal)
        #expect(HermesError.server(status: 409, code: "queue_full", message: "queue_full").isRefusal)
        #expect(HermesError.server(status: 429, code: "rate_limit_exceeded", message: "Too many concurrent runs (max 10)").isRefusal)
        #expect(!HermesError.server(status: 500, code: nil, message: "boom").isRefusal)
        #expect(!HermesError.unauthorized.isRefusal)
    }

    @Test func tryAgainOnlyWhereSendingAgainCanHelp() {
        #expect(HermesError.refused("Hermes could not safely reserve this session. Try again.").refusalOffersRetry)
        #expect(HermesError.server(status: 409, code: "queue_full", message: "queue_full").refusalOffersRetry)
        #expect(!HermesError.server(status: 404, code: "not_found", message: "not_found").refusalOffersRetry)
        #expect(!HermesError.server(status: 409, code: "permission_denied", message: "permission_denied").refusalOffersRetry)
    }

    @Test func stopSaysWhatElseItEnded() {
        #expect(StopReceipt.line(helpersStopped: 0, approvalDeclined: false) == nil)
        #expect(StopReceipt.line(helpersStopped: 1, approvalDeclined: false) == "Stop also stopped 1 helper.")
        #expect(StopReceipt.line(helpersStopped: 2, approvalDeclined: true) == "Stop also stopped 2 helpers and declined the approval Hermes was waiting on.")
        #expect(StopReceipt.line(helpersStopped: 0, approvalDeclined: true) == "Stop also declined the approval Hermes was waiting on.")
    }
}
