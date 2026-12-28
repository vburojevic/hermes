import CoreGraphics
import Foundation

extension DeepReturnAnchor {
    /// The anchor's offset for a view whose top is at `viewTop` in a chat where the turn starts at
    /// `turnTop`. It counts from the turn, not from the start of the chat: rows load and leave
    /// above a turn, so its place in the chat isn't the same later (`docs/checkpoints.md` §2.1).
    public static func offset(viewTop: CGFloat, turnTop: CGFloat) -> Double {
        Double(viewTop - turnTop)
    }

    /// Where the view's top goes so the turn sits where it did, never above the chat's start.
    /// `nil` when no position was saved.
    public func viewTop(turnTop: CGFloat) -> CGFloat? {
        guard let scrollOffset else { return nil }
        return max(0, turnTop + CGFloat(scrollOffset))
    }
}

extension DeepReturnLink {
    /// The link of a turn in a chat's rows, found by the key its changes go by. The card is the
    /// one the turn's own `kanban_create` returned, with the board and project recorded beside it;
    /// the checkpoint is the one the gateway saved during the turn. A turn with neither gets
    /// neither: nothing is looked up by title (`docs/checkpoints.md` §2.1).
    public static func forTurn(
        key: String,
        in rows: [TranscriptItem],
        countsFromStart: Bool,
        gatewayID: UUID,
        profile: String,
        sessionID: String,
        checkpointHash: String?
    ) -> DeepReturnLink? {
        guard let turn = turn(key: key, in: rows) else { return nil }
        let number = ReviewDeskState.SourceTurnAnchor
            .changes(key, in: rows, countsFromStart: countsFromStart)?.turnNumber
        let card = turn.addedCards.first
        return forTurn(
            turn,
            gatewayID: gatewayID,
            profile: profile,
            sessionID: sessionID,
            turnNumber: number,
            explicitBoardCardID: explicitBoardCardID(from: turn),
            boardSlug: card?.board,
            boardProjectID: card?.projectID,
            explicitCheckpointHash: checkpointHash
        )
    }

    /// The turn whose changes go by `key`.
    public static func turn(key: String, in rows: [TranscriptItem]) -> AssistantTurn? {
        for row in rows.reversed() {
            if case .assistant(let turn) = row, turn.changesKey == key || turn.id == key { return turn }
        }
        return nil
    }
}

/// What Restore Files does with a checkpoint's changes: each file on its own, so the chat keeps
/// its turns. A file made after the checkpoint isn't in it and stays on disk.
public struct DeepReturnRestorePlan: Hashable, Sendable {
    /// What goes back, as the confirmation lists it.
    public var files: [CheckpointFileChange]
    /// Files whose full path the gateway shortened: they can't be restored one by one.
    public var unresolved: [CheckpointFileChange]

    public init(diff: CheckpointDiff) {
        let inCheckpoint = diff.files.filter { $0.change != .created }
        files = inCheckpoint.filter(\.pathIsExact)
        unresolved = inCheckpoint.filter { !$0.pathIsExact }
    }

    /// The path to ask the gateway for: a renamed file is in the checkpoint under its old name.
    public static func checkpointPath(of file: CheckpointFileChange) -> String {
        if case .renamed(let old) = file.change { return old }
        return file.path
    }
}

/// Whether a checkpoint lasts until its files are back. Hermes saves a checkpoint before each file
/// it restores, then prunes the folder to its newest ones (`docs/checkpoints.md` §1.1), so a long
/// restore from an old checkpoint could prune the one it reads from.
public enum DeepReturnRestoreRoom: Hashable, Sendable {
    /// It lasts; this many of the folder's oldest checkpoints may go.
    case lasts(pushingOut: Int)
    case runsOut
    case gone

    /// How many checkpoints Hermes keeps per folder unless its config says otherwise.
    public static let kept = 20

    /// `list` is newest first. Without one there is nothing to judge by, and the restore itself
    /// lists again before it starts.
    public init(checkpoint: Checkpoint, files: Int, list: CheckpointList?) {
        guard let list else { self = .lasts(pushingOut: 0); return }
        guard let current = list.current(checkpoint), let index = list.checkpoints.firstIndex(of: current) else {
            self = .gone
            return
        }
        // The last file is read after one new checkpoint for each file before it.
        guard index + files <= Self.kept else { self = .runsOut; return }
        self = .lasts(pushingOut: max(0, list.checkpoints.count + files - Self.kept))
    }

    public static func runsOutSentence(files: Int) -> String {
        "Hermes keeps the last \(kept) checkpoints and saves one before each file, so this one would go before all \(files) files are back. Restore All in Checkpoints puts back the whole folder."
    }
}

extension DeepReturnCheckpointRestoreConfirmation {
    /// The confirmation for a checkpoint's own diff: it lists what goes back, so files made after
    /// the checkpoint aren't in it.
    public init(checkpoint: Checkpoint, diff: CheckpointDiff?, fallbackAffectedFiles: [DeepReturnAffectedFile],
                list: CheckpointList? = nil, gatewayName: String, turnNumber: Int?, turnIsRunning: Bool, gatewayOnline: Bool) {
        let plan = diff.map(DeepReturnRestorePlan.init)
        self.init(
            checkpoint: DeepReturnCheckpointSummary(checkpoint: checkpoint),
            gatewayName: gatewayName,
            turnNumber: turnNumber,
            fallbackAffectedFiles: plan == nil ? fallbackAffectedFiles : [],
            turnIsRunning: turnIsRunning,
            gatewayOnline: gatewayOnline
        )
        if let plan {
            affectedFiles = plan.files.map(DeepReturnAffectedFile.init)
            unresolvedFiles = plan.unresolved.map(DeepReturnAffectedFile.init)
        }
        let room = DeepReturnRestoreRoom(checkpoint: checkpoint, files: plan?.files.count ?? 0, list: list)
        if case .lasts(let count) = room, plan?.files.isEmpty == false { checkpointsPushedOut = count }
        guard availability.isEnabled else { return }
        if room == .gone {
            availability = .disabledCheckpointGone(reason: CheckpointFailure.goneSentence)
        } else if let plan, plan.files.isEmpty {
            availability = .disabledNothingToRestore(reason: plan.unresolved.isEmpty
                ? "This checkpoint has nothing to put back. Files made since stay on disk."
                : "None of these files can go back on their own. Restore All in Checkpoints puts back the whole folder.")
        } else if let plan, room == .runsOut {
            availability = .disabledRunsOut(reason: DeepReturnRestoreRoom.runsOutSentence(files: plan.files.count))
        }
    }

    /// The subtitle with the time the checkpoint was saved, as the person's clock writes it.
    public func subtitle(savedAt time: String?) -> String {
        guard let time else { return subtitle }
        let turnWords = turnNumber.map { "Turn \($0)" } ?? "this turn"
        return subtitle.replacingOccurrences(of: "before \(turnWords)", with: "before \(turnWords) (\(time))")
    }

    /// The warning with that time: "Files created after 14:21 stay on disk."
    public func warningSummary(savedAt time: String?) -> String {
        guard let time else { return warningSummary }
        return warningSummary.replacingOccurrences(of: "after this checkpoint", with: "after \(time)")
    }
}
