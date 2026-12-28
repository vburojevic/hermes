import CoreGraphics
import Foundation
import HermesKit
import Testing

/// From a turn to its Board card and checkpoint and back (`docs/checkpoints.md` §2.1): the link a
/// chat's rows give a turn, the exact place it comes back to, and what Restore Files puts back.
@Suite("Deep-return trip")
struct DeepReturnTripTests {
    private let gateway = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let hash = "8a4f2c910b3e4d5f6a7c8e901234567890abcdef"

    private func cardTurn(id: String, call: String) -> AssistantTurn {
        AssistantTurn(id: id, steps: [.tool(ToolActivity(
            id: call, name: "kanban_create", arguments: .object(["title": .string("Wake reconnect backoff")]),
            result: #"{"ok": true, "task_id": "t_d0000142", "status": "ready", "project_id": "p_4f2a9c1e"}"#,
            status: .succeeded
        ))], answer: "Created the card.")
    }

    private var rows: [TranscriptItem] {
        [
            .user(UserEntry(id: "u1", text: "Fix the reconnect")),
            .assistant(cardTurn(id: "a1", call: "call_1")),
            .user(UserEntry(id: "u2", text: "Tighten the jitter")),
            .assistant(AssistantTurn(id: "a2", answer: "Done, for Wake reconnect backoff (t_d0000142).")),
        ]
    }

    private func link(_ key: String, fromStart: Bool = true, checkpoint: String? = nil) -> DeepReturnLink? {
        DeepReturnLink.forTurn(key: key, in: rows, countsFromStart: fromStart, gatewayID: gateway,
                               profile: "researcher", sessionID: "dr_linked_turn", checkpointHash: checkpoint)
    }

    @Test("A turn links to the card its own tool call returned and the checkpoint saved during it")
    func linkOfATurn() throws {
        let turn = cardTurn(id: "a1", call: "call_1")
        let link = try #require(link(turn.changesKey, checkpoint: hash))
        #expect(link.turnID == "a1" && link.turnNumber == 1)
        #expect(link.boardCardID == "t_d0000142" && link.boardProjectID == "p_4f2a9c1e")
        #expect(link.checkpointHash == hash)
        #expect(link.hasExplicitExternalLinks)
    }

    @Test("A turn that only names a card in words has no links")
    func noLinkFromWords() throws {
        let link = try #require(link("a2"))
        #expect(link.boardCardID == nil && link.checkpointHash == nil)
        #expect(!link.hasExplicitExternalLinks)
        #expect(self.link("gone") == nil)
    }

    @Test("A chat with earlier messages still to load doesn't number its turns")
    func unnumbered() throws {
        #expect(try #require(link("a2")).turnNumber == 2)
        #expect(try #require(link("a2", fromStart: false)).turnNumber == nil)
    }

    @Test("Back to Turn N lands at the same place in the turn, wherever the turn is in the chat now",
          arguments: [(1_200, 900), (640, 900), (900, 900)] as [(CGFloat, CGFloat)])
    func exactOffset(viewTop: CGFloat, turnTop: CGFloat) throws {
        let anchor = anchor(offset: DeepReturnAnchor.offset(viewTop: viewTop, turnTop: turnTop))
        #expect(anchor.viewTop(turnTop: turnTop) == viewTop)
        // Earlier messages loaded above it since.
        #expect(anchor.viewTop(turnTop: turnTop + 5_000) == viewTop + 5_000)
    }

    @Test("The place is never above the chat's start, and there's none when none was saved")
    func offsetEdges() {
        #expect(anchor(offset: -400).viewTop(turnTop: 100) == 0)
        #expect(anchor(offset: nil).viewTop(turnTop: 100) == nil)
    }

    private func anchor(offset: Double?) -> DeepReturnAnchor {
        DeepReturnAnchor(gatewayID: gateway, profile: "researcher", sessionID: "dr_linked_turn", turnID: "a1",
                         turnNumber: 1, scrollOffset: offset, focusedElementID: "deepReturn.board")
    }

    private var diff: CheckpointDiff {
        CheckpointDiff(files: [
            CheckpointFileChange(path: "Sources/Sync/Reconnect.swift", added: 28, removed: 9),
            CheckpointFileChange(path: "Tests/Sync/WakeTests.swift", added: 24, removed: 0, change: .created),
            CheckpointFileChange(path: "Sources/Sync/Backoff.swift", added: 1, removed: 1, change: .renamed(from: "Sources/Backoff.swift")),
            CheckpointFileChange(path: ".../Deep/Path.swift", added: 1, removed: 0, pathIsExact: false),
        ], added: 54, removed: 10, isShortened: false)
    }

    @Test("Restore Files puts back what the checkpoint holds and leaves files made since")
    func restorePlan() {
        let plan = DeepReturnRestorePlan(diff: diff)
        #expect(plan.files.map(\.path) == ["Sources/Sync/Reconnect.swift", "Sources/Sync/Backoff.swift"])
        #expect(plan.unresolved.map(\.path) == [".../Deep/Path.swift"])
        #expect(plan.files.map(DeepReturnRestorePlan.checkpointPath) == ["Sources/Sync/Reconnect.swift", "Sources/Backoff.swift"])
    }

    @Test("The confirmation lists what goes back and names the time the checkpoint was saved")
    func confirmation() {
        let checkpoint = Checkpoint(hash: hash, date: Date(timeIntervalSince1970: 1_760_000_000), message: "auto: before write_file")
        func ask(running: Bool = false, online: Bool = true) -> DeepReturnCheckpointRestoreConfirmation {
            DeepReturnCheckpointRestoreConfirmation(
                checkpoint: checkpoint, diff: diff, fallbackAffectedFiles: [], gatewayName: "Studio Mac",
                turnNumber: 4, turnIsRunning: running, gatewayOnline: online
            )
        }
        #expect(ask().affectedFiles.map(\.path) == ["Sources/Sync/Reconnect.swift", "Sources/Sync/Backoff.swift"])
        #expect(ask().subtitle(savedAt: "14:21").contains("before Turn 4 (14:21)"))
        #expect(ask().warningSummary(savedAt: "14:21").contains("after 14:21"))
        #expect(ask().subtitle(savedAt: nil) == ask().subtitle)
        #expect(ask().isRestoreEnabled)
        #expect(!ask(running: true).isRestoreEnabled && !ask(online: false).isRestoreEnabled)
    }

    // MARK: Whether the checkpoint can be put back

    /// `count` checkpoints a minute apart, newest first, with `hash` at `index`.
    private func list(_ count: Int, checkpointAt index: Int) -> CheckpointList {
        CheckpointList(enabled: true, checkpoints: (0..<count).map { place in
            Checkpoint(hash: place == index ? hash : "\(place)", date: Date(timeIntervalSince1970: 1_760_000_000 - Double(place * 60)),
                       message: "auto: before write_file")
        })
    }

    private func ask(_ files: [CheckpointFileChange], in list: CheckpointList?, at index: Int = 0,
                     running: Bool = false) -> DeepReturnCheckpointRestoreConfirmation {
        DeepReturnCheckpointRestoreConfirmation(
            checkpoint: self.list(index + 1, checkpointAt: index).checkpoints[index],
            diff: CheckpointDiff(files: files, added: 1, removed: 1, isShortened: false), fallbackAffectedFiles: [], list: list,
            gatewayName: "Studio Mac", turnNumber: 4, turnIsRunning: running, gatewayOnline: true
        )
    }

    private func files(_ count: Int) -> [CheckpointFileChange] {
        (0..<count).map { CheckpointFileChange(path: "Sources/File\($0).swift", added: 1, removed: 1) }
    }

    @Test("Files that can't go back on their own are named, and the rest still go back")
    func unresolvedFilesAreNamed() {
        let some = ask(diff.files, in: list(3, checkpointAt: 0))
        #expect(some.isRestoreEnabled)
        #expect(some.unresolvedFiles.map(\.path) == [".../Deep/Path.swift"])
        #expect(some.unresolvedFilesNote == "This file can't go back on its own, because Hermes shortened its path.")
        #expect(ask(files(2), in: list(3, checkpointAt: 0)).unresolvedFilesNote == nil)
    }

    @Test("With no file that can go back, Restore Files is off and says why")
    func nothingToRestore() {
        let shortened = ask([diff.files[3]], in: list(3, checkpointAt: 0))
        #expect(!shortened.isRestoreEnabled)
        #expect(shortened.disabledReason?.contains("Restore All in Checkpoints") == true)
        #expect(shortened.subtitle(savedAt: "14:21") == "Saved before Turn 4 (14:21) on Studio Mac.")
        let onlyNew = ask([diff.files[1]], in: list(3, checkpointAt: 0))
        #expect(!onlyNew.isRestoreEnabled)
        #expect(onlyNew.disabledReason == "This checkpoint has nothing to put back. Files made since stay on disk.")
        // A running turn is the reason that passes by itself, so it is said first.
        #expect(ask([diff.files[3]], in: list(3, checkpointAt: 0), running: true).disabledReason?.contains("still working") == true)
    }

    @Test("A restore is refused when Hermes would prune its checkpoint before the last file",
          arguments: [(0, 20, true), (0, 21, false), (15, 5, true), (15, 6, false), (19, 1, true), (19, 2, false)])
    func roomForEveryFile(index: Int, count: Int, lasts: Bool) {
        let ask = ask(files(count), in: list(20, checkpointAt: index), at: index)
        #expect(ask.isRestoreEnabled == lasts)
        if lasts {
            #expect(ask.checkpointsPushedOut == count)
        } else {
            #expect(ask.disabledReason == DeepReturnRestoreRoom.runsOutSentence(files: count))
        }
    }

    @Test("The confirmation says when the oldest checkpoints may go")
    func oldestMayGo() {
        #expect(ask(files(2), in: list(18, checkpointAt: 0)).checkpointsPushedOutNote == nil)
        #expect(ask(files(3), in: list(18, checkpointAt: 0)).warningSummary.hasSuffix("so the oldest one may go."))
        #expect(ask(files(4), in: list(18, checkpointAt: 0)).warningSummary.hasSuffix("so the oldest 2 may go."))
        #expect(ask(files(4), in: nil).checkpointsPushedOutNote == nil)
    }

    @Test("A checkpoint keeps its place when Hermes gives it a new hash, and is gone when it isn't listed")
    func knownByTimeAndMessage() throws {
        let old = list(3, checkpointAt: 1)
        var renumbered = old
        renumbered.checkpoints = old.checkpoints.map { Checkpoint(hash: "new" + $0.hash, date: $0.date, message: $0.message) }
        #expect(renumbered.current(old.checkpoints[1])?.hash == "new" + hash)
        #expect(old.current(old.checkpoints[1])?.hash == hash)
        #expect(renumbered.current(Checkpoint(hash: hash, date: nil, message: "auto: before write_file")) == nil)
        renumbered.checkpoints.remove(at: 1)
        #expect(renumbered.current(old.checkpoints[1]) == nil)
        #expect(ask(files(1), in: renumbered, at: 1).disabledReason == CheckpointFailure.goneSentence)
    }
}
