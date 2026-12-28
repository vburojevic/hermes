import Foundation

// Verified deep-return to exact change (`docs/inspector.md`, `docs/board.md`,
// `docs/checkpoints.md`).
//
// Invariants:
// - Every internal deep-return destination binds gateway ID, Bot profile, chat/session ID, turn ID,
//   and explicit optional `boardCardID` and `checkpointHash`.
// - A turn is NEVER joined to a Board card or checkpoint by title or fuzzy matching.
// - Opening a deep-return destination revalidates gateway and profile scope first: mismatches
//   return a neutral `hand.raised` refusal and NEVER switch profiles or gateways silently.
// - A deleted Board card (404) preserves access to the source turn and its verified diff.
// - An unavailable backend returns a `caution` state with Retry while keeping the readable turn
//   transcript and local diff available.
// - Restoring a checkpoint always carries explicit confirmation metadata (affected files, warning
//   that later edits are replaced while files created after stay, and pre-rollback snapshot note)
//   and is disabled while a turn is running or the gateway is offline.

/// Tone token for deep-return banners and edge cards.
public enum DeepReturnTone: Equatable, Hashable, Sendable, Codable {
    /// Neutral surface card (deleted Board card, profile/gateway mismatch refusal — never red).
    case neutral
    /// Amber caution surface (backend unavailable / degraded verification).
    case caution
    /// Verified green badge.
    case verified
    /// Destructive action (checkpoint restore confirmation button only).
    case destructive
}

/// Active window or chat identity against which every deep-return link is revalidated.
public struct DeepReturnScope: Hashable, Sendable, Codable {
    public var gatewayID: UUID
    public var gatewayName: String
    public var profile: String

    public init(gatewayID: UUID, gatewayName: String, profile: String) {
        self.gatewayID = gatewayID
        let trimmedGateway = gatewayName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gatewayName = trimmedGateway.isEmpty ? "Gateway" : trimmedGateway
        self.profile = DeepReturnLink.normalizeProfile(profile)
    }

    /// Display handle (`@researcher`, `@ops`, `@default`).
    public var profileHandle: String { "@\(profile)" }

    /// Compact scope label (`Studio Mac · @researcher`).
    public var displayLabel: String { "\(gatewayName) · \(profileHandle)" }
}

/// Exact scroll offset and focus target captured before leaving a turn, restored on `Back to Turn N`.
public struct DeepReturnAnchor: Hashable, Sendable, Codable {
    public var gatewayID: UUID
    public var profile: String
    public var sessionID: String
    public var turnID: String
    public var turnNumber: Int?
    /// Exact vertical scroll offset in points (Foundation-only; converted to CGFloat in views).
    public var scrollOffset: Double?
    /// Identifier of the focused element / focus ring to restore when returning.
    public var focusedElementID: String?
    public var capturedAt: Date?

    public init(
        gatewayID: UUID,
        profile: String,
        sessionID: String,
        turnID: String,
        turnNumber: Int? = nil,
        scrollOffset: Double? = nil,
        focusedElementID: String? = nil,
        capturedAt: Date? = nil
    ) {
        self.gatewayID = gatewayID
        self.profile = DeepReturnLink.normalizeProfile(profile)
        self.sessionID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.turnID = turnID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.turnNumber = turnNumber.flatMap { $0 > 0 ? $0 : nil }
        self.scrollOffset = scrollOffset
        self.focusedElementID = DeepReturnLink.normalizeOptionalID(focusedElementID)
        self.capturedAt = capturedAt
    }

    public var hasSavedPosition: Bool {
        scrollOffset != nil || focusedElementID != nil
    }

    /// Whether this anchor belongs to the exact gateway, profile, chat and turn being restored.
    public func matches(scope: DeepReturnScope, sessionID: String, turnID: String) -> Bool {
        gatewayID == scope.gatewayID
            && profile == scope.profile
            && self.sessionID == sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
            && self.turnID == turnID.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Motion and VoiceOver contract for deep-return jumps and `Back to Turn N`.
/// Under Reduce Motion or Low Power Mode navigation snaps atomically (0 ms, zero scroll flight)
/// with a single VoiceOver announcement.
public struct DeepReturnNavigationBehavior: Equatable, Hashable, Sendable {
    public var isInstant: Bool
    public var durationMilliseconds: Int
    public var allowsScrollFlight: Bool
    public var announcesOnceForVoiceOver: Bool
    public var voiceOverAnnouncement: String

    public init(
        isInstant: Bool,
        durationMilliseconds: Int,
        allowsScrollFlight: Bool,
        announcesOnceForVoiceOver: Bool = true,
        voiceOverAnnouncement: String
    ) {
        self.isInstant = isInstant
        self.durationMilliseconds = durationMilliseconds
        self.allowsScrollFlight = allowsScrollFlight
        self.announcesOnceForVoiceOver = announcesOnceForVoiceOver
        self.voiceOverAnnouncement = voiceOverAnnouncement
    }

    public static func forEnvironment(
        reduceMotion: Bool,
        lowPowerMode: Bool,
        turnNumber: Int?
    ) -> DeepReturnNavigationBehavior {
        let instant = reduceMotion || lowPowerMode
        let label = turnNumber.flatMap { $0 > 0 ? "Turn \($0)" : nil } ?? "source turn"
        return DeepReturnNavigationBehavior(
            isInstant: instant,
            durationMilliseconds: instant ? 0 : 260,
            allowsScrollFlight: !instant,
            announcesOnceForVoiceOver: true,
            voiceOverAnnouncement: "Returned to \(label)"
        )
    }
}

/// Typed internal deep-return destination binding gateway, profile, chat, turn, and optional
/// explicit gateway IDs (`boardCardID`, `checkpointHash`).
///
/// This is an internal typed route, never constructed from untrusted markdown or web content.
/// Optional links stay `nil` unless an explicit gateway ID was recorded.
public struct DeepReturnLink: Hashable, Sendable, Codable {
    /// Which verified hop in the chain the person asked to open.
    public enum Target: Hashable, Sendable, Codable {
        /// Return to the originating turn in the transcript.
        case turn
        /// Open the turn's verified file diff / Inspector review, optionally focusing one file.
        case diff(filePath: String? = nil)
        /// Open the explicitly ID-linked Board card.
        case boardCard(id: String)
        /// Open the explicitly ID-linked checkpoint (or its restore confirmation).
        case checkpoint(hash: String)
    }

    public var gatewayID: UUID
    public var profile: String
    public var sessionID: String
    public var turnID: String
    public var turnNumber: Int?
    public var target: Target
    public var filePath: String?
    /// Explicit gateway Board card ID (`t_<hex>`). Nil when no explicit link was recorded.
    public var boardCardID: String?
    public var boardSlug: String?
    public var boardProjectID: String?
    /// Explicit gateway checkpoint commit hash. Nil when no explicit link was recorded.
    public var checkpointHash: String?

    public init(
        gatewayID: UUID,
        profile: String,
        sessionID: String,
        turnID: String,
        turnNumber: Int? = nil,
        target: Target = .diff(filePath: nil),
        filePath: String? = nil,
        boardCardID: String? = nil,
        boardSlug: String? = nil,
        boardProjectID: String? = nil,
        checkpointHash: String? = nil
    ) {
        self.gatewayID = gatewayID
        self.profile = Self.normalizeProfile(profile)
        self.sessionID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.turnID = turnID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.turnNumber = turnNumber.flatMap { $0 > 0 ? $0 : nil }

        let normalizedFile = Self.normalizeOptionalID(filePath)
        let normalizedCard = Self.normalizeOptionalID(boardCardID)
        let normalizedCheckpoint = Self.normalizeCheckpointHash(checkpointHash)

        switch target {
        case .turn:
            self.target = .turn
            self.filePath = normalizedFile
            self.boardCardID = normalizedCard
            self.checkpointHash = normalizedCheckpoint
        case .diff(let targetFile):
            let resolvedFile = Self.normalizeOptionalID(targetFile) ?? normalizedFile
            self.target = .diff(filePath: resolvedFile)
            self.filePath = resolvedFile
            self.boardCardID = normalizedCard
            self.checkpointHash = normalizedCheckpoint
        case .boardCard(let id):
            let resolvedCard = Self.normalizeOptionalID(id) ?? normalizedCard
            self.target = resolvedCard.map(Target.boardCard(id:)) ?? .turn
            self.filePath = normalizedFile
            self.boardCardID = resolvedCard
            self.checkpointHash = normalizedCheckpoint
        case .checkpoint(let hash):
            let resolvedHash = Self.normalizeCheckpointHash(hash) ?? normalizedCheckpoint
            self.target = resolvedHash.map(Target.checkpoint(hash:)) ?? .turn
            self.filePath = normalizedFile
            self.boardCardID = normalizedCard
            self.checkpointHash = resolvedHash
        }

        self.boardSlug = Self.normalizeOptionalID(boardSlug)
        self.boardProjectID = Self.normalizeOptionalID(boardProjectID)
    }

    /// True when the destination has non-empty session and turn identity.
    public var hasValidTurnIdentity: Bool {
        !sessionID.isEmpty && !turnID.isEmpty
    }

    public var hasExplicitBoardCard: Bool { boardCardID != nil }
    public var hasExplicitCheckpoint: Bool { checkpointHash != nil }
    public var hasExplicitExternalLinks: Bool { hasExplicitBoardCard || hasExplicitCheckpoint }

    /// Whether verifying this link requires the Bot Mode backend.
    /// Plain turn diffs (`TurnChanges`) live in the chat itself and work without Bot Mode.
    public var requiresBackendVerification: Bool {
        if hasExplicitExternalLinks { return true }
        switch target {
        case .boardCard, .checkpoint: return true
        case .turn, .diff: return false
        }
    }

    /// `"Turn 4"` when numbered, else `"Source turn"`.
    public var turnLabel: String {
        turnNumber.map { "Turn \($0)" } ?? "Source turn"
    }

    /// `"Back to Turn 4"` when numbered, else `"Back to source turn"`.
    public var backLabel: String {
        turnNumber.map { "Back to Turn \($0)" } ?? "Back to source turn"
    }

    /// Builds a typed link for a completed turn without ever inferring Board card or checkpoint IDs
    /// from titles or prose. Pass `explicitBoardCardID` / `explicitCheckpointHash` only from
    /// explicit gateway identity records.
    public static func forTurn(
        _ turn: AssistantTurn,
        gatewayID: UUID,
        profile: String,
        sessionID: String,
        turnNumber: Int? = nil,
        target: Target = .diff(filePath: nil),
        filePath: String? = nil,
        explicitBoardCardID: String? = nil,
        boardSlug: String? = nil,
        boardProjectID: String? = nil,
        explicitCheckpointHash: String? = nil
    ) -> DeepReturnLink {
        DeepReturnLink(
            gatewayID: gatewayID,
            profile: profile,
            sessionID: sessionID,
            turnID: turn.id,
            turnNumber: turnNumber,
            target: target,
            filePath: filePath,
            boardCardID: explicitBoardCardID,
            boardSlug: boardSlug,
            boardProjectID: boardProjectID,
            checkpointHash: explicitCheckpointHash
        )
    }

    /// Returns the explicit `task_id` recorded by a successful `kanban_create` call in `turn`, if
    /// any. Never inspects reply prose or card titles.
    public static func explicitBoardCardID(from turn: AssistantTurn) -> String? {
        turn.addedCards.first.flatMap { normalizeOptionalID($0.id) }
    }

    /// Normalizes a profile name: strips whitespace and an optional leading `@`. Empty defaults to `"default"`.
    public static func normalizeProfile(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("@") { trimmed.removeFirst() }
        trimmed = trimmed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "default" : trimmed
    }

    static func normalizeOptionalID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Normalizes an explicit checkpoint hash, stripping an optional `"cp-"` display prefix.
    /// Rejects short all-digit strings (`docs/checkpoints.md` §1.1: digits under 7 chars read as a
    /// list position on the gateway, not a verified hash) and non-hex strings.
    public static func normalizeCheckpointHash(_ raw: String?) -> String? {
        guard var trimmed = normalizeOptionalID(raw) else { return nil }
        if trimmed.lowercased().hasPrefix("cp-") {
            trimmed = String(trimmed.dropFirst(3))
        }
        guard trimmed.count >= 6, trimmed.allSatisfy(\.isHexDigit) else { return nil }
        if trimmed.count < 7, trimmed.allSatisfy(\.isNumber) { return nil }
        return trimmed.lowercased()
    }

    /// Display form (`cp-8a4f2c`) for a verified checkpoint hash.
    public static func shortCheckpointLabel(for hash: String) -> String {
        let normalized = normalizeCheckpointHash(hash) ?? hash.trimmingCharacters(in: .whitespacesAndNewlines)
        return "cp-\(normalized.prefix(6))"
    }
}

/// One file changed in a turn or affected by a checkpoint restore.
public struct DeepReturnAffectedFile: Identifiable, Hashable, Sendable, Codable {
    public enum Change: Hashable, Sendable, Codable {
        case modified
        case created
        case deleted
        case renamed(from: String)
        case rewritten
    }

    public var path: String
    public var added: Int
    public var removed: Int
    public var change: Change

    public var id: String { path }
    public var fileName: String { ProjectPath.lastComponent(path) }

    /// Compact line delta (`"+28 −9"`).
    public var deltaText: String { "+\(added) −\(removed)" }

    public init(path: String, added: Int, removed: Int, change: Change = .modified) {
        self.path = path
        self.added = max(0, added)
        self.removed = max(0, removed)
        self.change = change
    }

    public init(_ file: ChangedFile) {
        let mapped: Change = switch file.change {
        case .modified: .modified
        case .created: .created
        case .deleted: .deleted
        case .renamed(let from): .renamed(from: from)
        case .rewritten: .rewritten
        }
        self.init(path: file.path, added: file.added, removed: file.removed, change: mapped)
    }

    public init(_ file: CheckpointFileChange) {
        let mapped: Change = switch file.change {
        case .modified: .modified
        case .created: .created
        case .deleted: .deleted
        case .renamed(let from): .renamed(from: from)
        }
        self.init(path: file.path, added: file.added, removed: file.removed, change: mapped)
    }
}

/// State of the Bot Mode backend during deep-return revalidation.
public enum DeepReturnBackendState: Equatable, Hashable, Sendable {
    case available
    case unavailable(reason: String? = nil)
}

/// Snapshot of the originating turn supplied to the revalidator.
/// `title` is for display only and is NEVER used to match Board cards or checkpoints.
public struct DeepReturnTurnSnapshot: Hashable, Sendable {
    public var turnID: String
    public var turnNumber: Int?
    public var sessionID: String
    public var title: String?
    public var completedAt: Date?
    public var changedFiles: [DeepReturnAffectedFile]
    public var isRunning: Bool
    public var isTranscriptReadable: Bool

    public init(
        turnID: String,
        turnNumber: Int? = nil,
        sessionID: String,
        title: String? = nil,
        completedAt: Date? = nil,
        changedFiles: [DeepReturnAffectedFile] = [],
        isRunning: Bool = false,
        isTranscriptReadable: Bool = true
    ) {
        self.turnID = turnID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.turnNumber = turnNumber.flatMap { $0 > 0 ? $0 : nil }
        self.sessionID = sessionID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = title
        self.completedAt = completedAt
        self.changedFiles = changedFiles
        self.isRunning = isRunning
        self.isTranscriptReadable = isTranscriptReadable
    }

    public init(
        turn: AssistantTurn,
        sessionID: String,
        turnNumber: Int? = nil,
        title: String? = nil,
        completedAt: Date? = nil,
        isRunning: Bool = false,
        isTranscriptReadable: Bool = true
    ) {
        let changes = TurnChanges.of(turn)
        self.init(
            turnID: turn.id,
            turnNumber: turnNumber,
            sessionID: sessionID,
            title: title,
            completedAt: completedAt,
            changedFiles: changes.changedFiles.map(DeepReturnAffectedFile.init),
            isRunning: isRunning,
            isTranscriptReadable: isTranscriptReadable
        )
    }

    public var totalAdded: Int { changedFiles.reduce(0) { $0 + $1.added } }
    public var totalRemoved: Int { changedFiles.reduce(0) { $0 + $1.removed } }
}

/// Verified Board card summary bound strictly by explicit gateway card ID.
public struct DeepReturnBoardCardSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var displayID: String
    public var title: String
    public var column: String
    public var boardSlug: String?
    public var projectID: String?
    public var assignee: String?
    public var prNumber: Int?
    public var passedChecks: Int?
    public var totalChecks: Int?

    public init(
        id: String,
        displayID: String? = nil,
        title: String,
        column: String,
        boardSlug: String? = nil,
        projectID: String? = nil,
        assignee: String? = nil,
        prNumber: Int? = nil,
        passedChecks: Int? = nil,
        totalChecks: Int? = nil
    ) {
        self.id = id
        if let displayID, !displayID.isEmpty {
            self.displayID = displayID
        } else if let prNumber {
            self.displayID = "#\(prNumber)"
        } else {
            let short = id.hasPrefix("t_") ? String(id.dropFirst(2).suffix(4)) : String(id.suffix(4))
            self.displayID = "#\(short)"
        }
        self.title = title
        self.column = column
        self.boardSlug = DeepReturnLink.normalizeOptionalID(boardSlug)
        self.projectID = DeepReturnLink.normalizeOptionalID(projectID)
        self.assignee = DeepReturnLink.normalizeOptionalID(assignee)
        self.prNumber = prNumber
        self.passedChecks = passedChecks
        self.totalChecks = totalChecks
    }

    public init(card: BoardCard, checks: BoardChecks? = nil, boardSlug: String? = nil) {
        let total = checks?.checks.count
        let passed = checks?.checks.filter(\.passed).count
        self.init(
            id: card.id,
            displayID: checks?.prNumber.map { "#\($0)" } ?? "#\(card.shortID)",
            title: card.title,
            column: card.column,
            boardSlug: boardSlug,
            projectID: card.projectID,
            assignee: card.assignee,
            prNumber: checks?.prNumber,
            passedChecks: total.map { _ in passed ?? 0 },
            totalChecks: total
        )
    }

    public init(detail: BoardCardDetail, boardSlug: String? = nil) {
        self.init(card: detail.card, checks: detail.checks, boardSlug: boardSlug)
    }

    /// Plain-English status line (`Review · PR checks 3/3 passed · Verified ID`).
    public var statusLine: String {
        var parts = [BoardColumn(key: column, label: column).title]
        if let passed = passedChecks, let total = totalChecks, total > 0 {
            if passed == total {
                parts.append("PR checks \(passed)/\(total) passed")
            } else {
                parts.append("PR checks \(passed)/\(total)")
            }
        }
        parts.append("Verified ID")
        return parts.joined(separator: " · ")
    }
}

/// Outcome of verifying an explicit Board card ID against the gateway.
public enum DeepReturnBoardLookup: Hashable, Sendable {
    /// No explicit Board card ID was linked to the turn.
    case unlinked
    /// Explicit Board card ID matched a live card on the gateway.
    case verified(DeepReturnBoardCardSummary)
    /// Explicit Board card ID returned 404 (card deleted or removed).
    case deleted(cardID: String)
    /// Backend could not be reached to verify the explicit Board card ID.
    case unavailable(cardID: String, reason: String? = nil)
}

/// Verified checkpoint summary bound strictly by explicit gateway checkpoint hash.
public struct DeepReturnCheckpointSummary: Identifiable, Hashable, Sendable {
    public var hash: String
    public var shortHash: String
    public var savedAt: Date?
    public var message: String
    public var affectedFiles: [DeepReturnAffectedFile]
    /// `git checkout <hash> -- .` leaves files created after the checkpoint on disk.
    public var filesCreatedAfterStay: Bool
    /// Hermes saves a pre-rollback snapshot before restoring so a restore can be undone.
    public var savesPreRollbackSnapshot: Bool

    public var id: String { hash }

    public init(
        hash: String,
        shortHash: String? = nil,
        savedAt: Date? = nil,
        message: String = "",
        affectedFiles: [DeepReturnAffectedFile] = [],
        filesCreatedAfterStay: Bool = true,
        savesPreRollbackSnapshot: Bool = true
    ) {
        self.hash = DeepReturnLink.normalizeCheckpointHash(hash) ?? hash.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortHash = shortHash ?? DeepReturnLink.shortCheckpointLabel(for: self.hash)
        self.savedAt = savedAt
        self.message = message
        self.affectedFiles = affectedFiles
        self.filesCreatedAfterStay = filesCreatedAfterStay
        self.savesPreRollbackSnapshot = savesPreRollbackSnapshot
    }

    public init(checkpoint: Checkpoint, diff: CheckpointDiff? = nil) {
        self.init(
            hash: checkpoint.hash,
            savedAt: checkpoint.date,
            message: checkpoint.message,
            affectedFiles: diff?.files.map(DeepReturnAffectedFile.init) ?? [],
            filesCreatedAfterStay: true,
            savesPreRollbackSnapshot: true
        )
    }
}

/// Outcome of verifying an explicit checkpoint hash against the gateway.
public enum DeepReturnCheckpointLookup: Hashable, Sendable {
    /// No explicit checkpoint hash was linked to the turn.
    case unlinked
    /// Explicit checkpoint hash matched a live checkpoint on the gateway.
    case verified(DeepReturnCheckpointSummary)
    /// Explicit checkpoint hash is gone (for example pruned past the 20-checkpoint / 7-day limit).
    case pruned(hash: String)
    /// Backend could not be reached to verify the explicit checkpoint hash.
    case unavailable(hash: String, reason: String? = nil)
}

/// Whether the destructive Restore Files button in `checkpointRestoreConfirmSheet` is enabled.
public enum DeepReturnRestoreAvailability: Equatable, Hashable, Sendable {
    case available
    case disabledTurnRunning(reason: String)
    case disabledGatewayOffline(reason: String)
    /// The checkpoint isn't in the folder's list any more.
    case disabledCheckpointGone(reason: String)
    /// No file in it can go back on its own.
    case disabledNothingToRestore(reason: String)
    /// Hermes would prune the checkpoint before every file is back.
    case disabledRunsOut(reason: String)

    public var isEnabled: Bool {
        if case .available = self { return true }
        return false
    }

    public var disabledReason: String? {
        switch self {
        case .available: nil
        case .disabledTurnRunning(let reason), .disabledGatewayOffline(let reason), .disabledCheckpointGone(let reason),
             .disabledNothingToRestore(let reason), .disabledRunsOut(let reason): reason
        }
    }
}

/// Explicit confirmation metadata required before any checkpoint restore (`checkpointRestoreConfirmSheet`).
public struct DeepReturnCheckpointRestoreConfirmation: Hashable, Sendable {
    public var checkpointHash: String
    public var shortHash: String
    public var gatewayName: String
    public var turnNumber: Int?
    public var savedAt: Date?
    public var affectedFiles: [DeepReturnAffectedFile]
    /// Files that changed but can't go back on their own, because Hermes shortened their paths.
    public var unresolvedFiles: [DeepReturnAffectedFile] = []
    /// How many of the folder's oldest checkpoints the restore's own snapshots push out.
    public var checkpointsPushedOut = 0
    /// Files created after the checkpoint stay on disk (`docs/checkpoints.md` §1.1).
    public var filesCreatedAfterStay: Bool
    /// Hermes saves a pre-rollback snapshot before overwriting files.
    public var savesPreRollbackSnapshot: Bool
    /// Always true: deep-return never auto-restores a checkpoint without confirmation.
    public var requiresExplicitConfirmation: Bool
    public var availability: DeepReturnRestoreAvailability
    public var cancelTitle: String
    public var confirmTitle: String

    public init(
        checkpoint: DeepReturnCheckpointSummary,
        gatewayName: String,
        turnNumber: Int?,
        fallbackAffectedFiles: [DeepReturnAffectedFile] = [],
        turnIsRunning: Bool,
        gatewayOnline: Bool
    ) {
        self.checkpointHash = checkpoint.hash
        self.shortHash = checkpoint.shortHash
        self.gatewayName = gatewayName
        self.turnNumber = turnNumber
        self.savedAt = checkpoint.savedAt
        self.affectedFiles = checkpoint.affectedFiles.isEmpty ? fallbackAffectedFiles : checkpoint.affectedFiles
        self.filesCreatedAfterStay = checkpoint.filesCreatedAfterStay
        self.savesPreRollbackSnapshot = checkpoint.savesPreRollbackSnapshot
        self.requiresExplicitConfirmation = true
        self.cancelTitle = "Cancel"
        self.confirmTitle = "Restore Files"
        if turnIsRunning {
            self.availability = .disabledTurnRunning(reason: "Hermes is still working. Restore is available when it stops.")
        } else if !gatewayOnline {
            self.availability = .disabledGatewayOffline(reason: "\(gatewayName) is offline. Restoring waits until it's back.")
        } else {
            self.availability = .available
        }
    }

    public var isRestoreEnabled: Bool { availability.isEnabled }
    public var disabledReason: String? { availability.disabledReason }

    public var title: String { "Restore checkpoint \(shortHash)?" }

    public var subtitle: String {
        let count = affectedFiles.count
        let fileWords = count == 1 ? "this file" : "these \(count) files"
        let turnWords = turnNumber.map { "Turn \($0)" } ?? "this turn"
        guard count > 0 else { return "Saved before \(turnWords) on \(gatewayName)." }
        return "Puts \(fileWords) back as they were before \(turnWords) on \(gatewayName)."
    }

    public var laterEditsReplacedNote: String {
        "Later edits to these files are replaced."
    }

    public var createdFilesStayNote: String {
        "Files created after this checkpoint stay on disk."
    }

    public var preRollbackSnapshotNote: String {
        "A pre-rollback snapshot is saved first."
    }

    /// Named above the files a restore leaves as they are.
    public var unresolvedFilesNote: String? {
        switch unresolvedFiles.count {
        case 0: nil
        case 1: "This file can't go back on its own, because Hermes shortened its path."
        default: "These files can't go back on their own, because Hermes shortened their paths."
        }
    }

    public var checkpointsPushedOutNote: String? {
        switch checkpointsPushedOut {
        case ...0: nil
        case 1: "Hermes keeps the last \(DeepReturnRestoreRoom.kept) checkpoints, so the oldest one may go."
        default: "Hermes keeps the last \(DeepReturnRestoreRoom.kept) checkpoints, so the oldest \(checkpointsPushedOut) may go."
        }
    }

    public var warningSummary: String {
        var parts = [laterEditsReplacedNote]
        if filesCreatedAfterStay { parts.append(createdFilesStayNote) }
        if savesPreRollbackSnapshot { parts.append(preRollbackSnapshotNote) }
        if let checkpointsPushedOutNote { parts.append(checkpointsPushedOutNote) }
        return parts.joined(separator: " ")
    }
}

/// Scoped revalidation bar (`deepReturnRevalidationBar`): `Back to Turn N` + `Verified` badge.
public struct DeepReturnRevalidationBar: Hashable, Sendable {
    public var backTitle: String
    public var scopeSubtitle: String
    public var badgeTitle: String
    public var badgeSymbol: String
    public var badgeTone: DeepReturnTone
    public var anchor: DeepReturnAnchor?

    public init(scope: DeepReturnScope, link: DeepReturnLink, anchor: DeepReturnAnchor?) {
        self.backTitle = link.backLabel
        let validAnchor = anchor.flatMap { $0.matches(scope: scope, sessionID: link.sessionID, turnID: link.turnID) ? $0 : nil }
        self.anchor = validAnchor
        if validAnchor?.hasSavedPosition == true {
            self.scopeSubtitle = "\(scope.displayLabel) · Scroll & focus saved"
        } else {
            self.scopeSubtitle = scope.displayLabel
        }
        self.badgeTitle = "Verified"
        self.badgeSymbol = "checkmark.shield.fill"
        self.badgeTone = .verified
    }
}

/// Verified source turn summary in the deep-return chain.
public struct DeepReturnVerifiedTurn: Hashable, Sendable {
    public var turnID: String
    public var turnNumber: Int?
    public var sessionID: String
    public var completedAt: Date?
    public var changedFiles: [DeepReturnAffectedFile]
    public var totalAdded: Int
    public var totalRemoved: Int
    public var isRunning: Bool

    public init(snapshot: DeepReturnTurnSnapshot) {
        self.turnID = snapshot.turnID
        self.turnNumber = snapshot.turnNumber
        self.sessionID = snapshot.sessionID
        self.completedAt = snapshot.completedAt
        self.changedFiles = snapshot.changedFiles
        self.totalAdded = snapshot.totalAdded
        self.totalRemoved = snapshot.totalRemoved
        self.isRunning = snapshot.isRunning
    }

    public var turnLabel: String {
        turnNumber.map { "Turn \($0)" } ?? "Source turn"
    }
}

/// Verified file diff / Inspector hop in the deep-return chain.
public struct DeepReturnInspectorStep: Hashable, Sendable {
    public var turnID: String
    public var focusedFilePath: String?
    public var changedFiles: [DeepReturnAffectedFile]
    public var totalAdded: Int
    public var totalRemoved: Int

    public init(turn: DeepReturnVerifiedTurn, requestedFilePath: String?) {
        self.turnID = turn.turnID
        if let requested = requestedFilePath, turn.changedFiles.contains(where: { $0.path == requested }) {
            self.focusedFilePath = requested
        } else {
            self.focusedFilePath = turn.changedFiles.first?.path
        }
        self.changedFiles = turn.changedFiles
        self.totalAdded = turn.totalAdded
        self.totalRemoved = turn.totalRemoved
    }

    public var isAvailable: Bool { !changedFiles.isEmpty }
}

/// Verified deep-return chain (`deepReturnChainCard` when `.linked`, `deepReturnNoLinkCard` when `.noExternalLinks`).
public struct DeepReturnVerifiedChain: Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        /// Turn -> file diff -> Inspector -> explicit Board card and/or explicit checkpoint.
        case linked
        /// Turn without explicit Board card or checkpoint ID: verified diff and source turn only.
        case noExternalLinks
    }

    public var link: DeepReturnLink
    public var scope: DeepReturnScope
    public var revalidationBar: DeepReturnRevalidationBar
    public var turn: DeepReturnVerifiedTurn
    public var inspectorReview: DeepReturnInspectorStep
    public var boardCard: DeepReturnBoardCardSummary?
    public var checkpoint: DeepReturnCheckpointSummary?
    /// Set when an explicit checkpoint hash was linked but is no longer present on the gateway.
    public var prunedCheckpointHash: String?
    /// Present whenever a verified explicit checkpoint exists; always requires confirmation.
    public var restoreConfirmation: DeepReturnCheckpointRestoreConfirmation?
    public var kind: Kind
    public var footnote: String

    public init(
        link: DeepReturnLink,
        scope: DeepReturnScope,
        revalidationBar: DeepReturnRevalidationBar,
        turn: DeepReturnVerifiedTurn,
        inspectorReview: DeepReturnInspectorStep,
        boardCard: DeepReturnBoardCardSummary?,
        checkpoint: DeepReturnCheckpointSummary?,
        prunedCheckpointHash: String?,
        restoreConfirmation: DeepReturnCheckpointRestoreConfirmation?
    ) {
        self.link = link
        self.scope = scope
        self.revalidationBar = revalidationBar
        self.turn = turn
        self.inspectorReview = inspectorReview
        self.boardCard = boardCard
        self.checkpoint = checkpoint
        self.prunedCheckpointHash = prunedCheckpointHash
        self.restoreConfirmation = restoreConfirmation
        // A pruned explicit checkpoint is still a recorded link: the chain card names it as gone,
        // so the turn is never described as having no links.
        let hasExplicitLink = boardCard != nil || checkpoint != nil || prunedCheckpointHash != nil
        self.kind = hasExplicitLink ? .linked : .noExternalLinks
        if let prunedCheckpointHash {
            let short = DeepReturnLink.shortCheckpointLabel(for: prunedCheckpointHash)
            self.footnote = "Checkpoint \(short) is no longer on \(scope.gatewayName). The turn diff is still available."
        } else {
            self.footnote = switch self.kind {
            case .linked:
                "Links are verified by gateway ID on open. No title matching."
            case .noExternalLinks:
                "No linked Board card or checkpoint recorded for this turn."
            }
        }
    }
}

/// Explicit deleted Board card (404) state (`missingBoardRow`): neutral card preserving Turn diff access.
public struct DeepReturnMissingBoardCard: Hashable, Sendable {
    public var link: DeepReturnLink
    public var scope: DeepReturnScope
    public var cardID: String
    public var displayCardID: String
    public var tone: DeepReturnTone
    public var symbol: String
    public var title: String
    public var message: String
    public var returnActionTitle: String
    public var revalidationBar: DeepReturnRevalidationBar
    public var turn: DeepReturnVerifiedTurn
    public var inspectorReview: DeepReturnInspectorStep
    public var checkpoint: DeepReturnCheckpointSummary?
    public var restoreConfirmation: DeepReturnCheckpointRestoreConfirmation?
    public var preservesTurnDiffAccess: Bool

    public init(
        link: DeepReturnLink,
        scope: DeepReturnScope,
        cardID: String,
        revalidationBar: DeepReturnRevalidationBar,
        turn: DeepReturnVerifiedTurn,
        inspectorReview: DeepReturnInspectorStep,
        checkpoint: DeepReturnCheckpointSummary?,
        restoreConfirmation: DeepReturnCheckpointRestoreConfirmation?
    ) {
        self.link = link
        self.scope = scope
        self.cardID = cardID
        let short = cardID.hasPrefix("t_") ? String(cardID.dropFirst(2).suffix(4)) : cardID
        self.displayCardID = "#\(short)"
        self.tone = .neutral
        self.symbol = "questionmark.circle"
        self.title = "Board card \(self.displayCardID) was deleted"
        self.message = "Removed on \(scope.gatewayName). Source \(turn.turnLabel) and its diff remain available."
        self.returnActionTitle = turn.turnLabel
        self.revalidationBar = revalidationBar
        self.turn = turn
        self.inspectorReview = inspectorReview
        self.checkpoint = checkpoint
        self.restoreConfirmation = restoreConfirmation
        self.preservesTurnDiffAccess = true
    }
}

/// Neutral refusal (`profileMismatchRow`) when a deep-return link belongs to another gateway or
/// profile. Never switches silently; offers explicit `Stay Here` and `Switch to @profile`.
public struct DeepReturnScopeMismatch: Hashable, Sendable {
    public enum Kind: Equatable, Hashable, Sendable {
        case gateway
        case profile
        case gatewayAndProfile
    }

    public var link: DeepReturnLink
    public var kind: Kind
    public var requestedGatewayID: UUID
    public var requestedGatewayName: String?
    public var requestedProfile: String
    public var activeScope: DeepReturnScope
    public var tone: DeepReturnTone
    public var symbol: String
    public var title: String
    public var message: String
    public var stayActionTitle: String
    public var switchActionTitle: String
    /// True when the requested gateway/profile is available to switch to on explicit tap.
    public var canExplicitlySwitch: Bool
    /// Invariant: revalidation never silently switches profiles or gateways.
    public var didSwitchSilently: Bool

    public init(
        link: DeepReturnLink,
        kind: Kind,
        requestedGatewayName: String?,
        activeScope: DeepReturnScope,
        canExplicitlySwitch: Bool
    ) {
        self.link = link
        self.kind = kind
        self.requestedGatewayID = link.gatewayID
        self.requestedGatewayName = DeepReturnLink.normalizeOptionalID(requestedGatewayName)
        self.requestedProfile = link.profile
        self.activeScope = activeScope
        self.tone = .neutral
        self.symbol = "hand.raised"
        self.title = "Different profile or gateway"
        let requestedHandle = "@\(link.profile)"
        let targetScopeLabel: String
        if let name = self.requestedGatewayName {
            targetScopeLabel = "\(name) · \(requestedHandle)"
        } else if kind == .profile {
            targetScopeLabel = "\(activeScope.gatewayName) · \(requestedHandle)"
        } else {
            targetScopeLabel = "another gateway · \(requestedHandle)"
        }
        self.message = "This link belongs to \(targetScopeLabel). Active chat is \(activeScope.profileHandle). Not opened."
        self.stayActionTitle = "Stay Here"
        switch kind {
        case .profile:
            self.switchActionTitle = "Switch to \(requestedHandle)"
        case .gateway, .gatewayAndProfile:
            if let name = self.requestedGatewayName {
                self.switchActionTitle = "Switch to \(name) · \(requestedHandle)"
            } else {
                self.switchActionTitle = "Switch to \(requestedHandle)"
            }
        }
        self.canExplicitlySwitch = canExplicitlySwitch
        self.didSwitchSilently = false
    }
}

/// Caution state (`backendUnavailableRow`) when the Bot Mode backend cannot verify Board or
/// checkpoint links, keeping the source turn transcript readable when present and offering `Retry`.
public struct DeepReturnBackendUnavailable: Hashable, Sendable {
    public var link: DeepReturnLink
    public var scope: DeepReturnScope
    public var tone: DeepReturnTone
    public var symbol: String
    public var title: String
    public var message: String
    public var retryActionTitle: String
    public var reason: String?
    public var revalidationBar: DeepReturnRevalidationBar?
    public var turn: DeepReturnVerifiedTurn?
    public var inspectorReview: DeepReturnInspectorStep?
    public var isTranscriptReadable: Bool
    public var preservesTurnDiffAccess: Bool
    public var unverifiedBoardCardID: String?
    public var unverifiedCheckpointHash: String?

    public init(
        link: DeepReturnLink,
        scope: DeepReturnScope,
        reason: String?,
        revalidationBar: DeepReturnRevalidationBar?,
        turn: DeepReturnVerifiedTurn?,
        inspectorReview: DeepReturnInspectorStep?,
        isTranscriptReadable: Bool
    ) {
        self.link = link
        self.scope = scope
        self.tone = .caution
        self.symbol = "wifi.slash"
        self.title = "Backend unavailable"
        let turnLabel = turn?.turnLabel ?? link.turnLabel
        if isTranscriptReadable {
            self.message = "Can't verify Board or checkpoint links on \(scope.gatewayName). \(turnLabel) transcript is readable."
        } else {
            self.message = "Can't reach \(scope.gatewayName) to verify this link."
        }
        self.retryActionTitle = "Retry"
        self.reason = DeepReturnLink.normalizeOptionalID(reason)
        self.revalidationBar = revalidationBar
        self.turn = turn
        self.inspectorReview = inspectorReview
        self.isTranscriptReadable = isTranscriptReadable
        self.preservesTurnDiffAccess = isTranscriptReadable && (inspectorReview?.isAvailable == true)
        self.unverifiedBoardCardID = link.boardCardID
        self.unverifiedCheckpointHash = link.checkpointHash
    }
}

/// Explicit state when the referenced turn ID does not exist in the verified chat scope.
public struct DeepReturnMissingTurn: Hashable, Sendable {
    public var link: DeepReturnLink
    public var scope: DeepReturnScope
    public var tone: DeepReturnTone
    public var symbol: String
    public var title: String
    public var message: String
    /// The way out: the chat without its turn.
    public var openChatActionTitle: String

    public init(link: DeepReturnLink, scope: DeepReturnScope) {
        self.link = link
        self.scope = scope
        self.tone = .neutral
        self.symbol = "questionmark.circle"
        self.title = "\(link.turnLabel) is unavailable"
        self.message = "That turn isn't in this chat on \(scope.gatewayName)."
        self.openChatActionTitle = "Open Chat"
    }
}

/// Complete typed result of scoped deep-return revalidation.
public enum DeepReturnValidationOutcome: Hashable, Sendable {
    case verified(DeepReturnVerifiedChain)
    case missingBoardCard(DeepReturnMissingBoardCard)
    case refusedScopeMismatch(DeepReturnScopeMismatch)
    case backendUnavailable(DeepReturnBackendUnavailable)
    case missingTurn(DeepReturnMissingTurn)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    public var didSwitchScopeSilently: Bool { false }
}

/// Pure and async scoped revalidator for deep-return links.
public enum DeepReturnRevalidator {
    // MARK: Strict ID-only matchers (never title or fuzzy matching)

    /// Matches a Board card ONLY by exact explicit `boardCardID`.
    /// Never inspects `card.title` or fuzzy text; returns `.unlinked` when `explicitID` is nil/empty.
    public static func matchBoardCard(
        explicitID: String?,
        in cards: [BoardCard],
        checks: [String: BoardChecks] = [:],
        boardSlug: String? = nil
    ) -> DeepReturnBoardLookup {
        guard let cardID = DeepReturnLink.normalizeOptionalID(explicitID) else {
            return .unlinked
        }
        guard let card = cards.first(where: { $0.id == cardID }) else {
            return .deleted(cardID: cardID)
        }
        return .verified(DeepReturnBoardCardSummary(card: card, checks: checks[card.id], boardSlug: boardSlug))
    }

    /// Matches a checkpoint ONLY by exact explicit normalized `checkpointHash` (or an unambiguous
    /// hex prefix of at least 6 characters when a short explicit hash was recorded).
    /// Never matches by `checkpoint.message`, turn title, or timestamp; returns `.unlinked` when
    /// `explicitHash` is nil or invalid.
    public static func matchCheckpoint(
        explicitHash: String?,
        in checkpoints: [Checkpoint],
        diff: CheckpointDiff? = nil
    ) -> DeepReturnCheckpointLookup {
        guard let normalized = DeepReturnLink.normalizeCheckpointHash(explicitHash) else {
            return .unlinked
        }
        let matches = checkpoints.filter { checkpoint in
            guard let candidate = DeepReturnLink.normalizeCheckpointHash(checkpoint.hash) else { return false }
            return checkpointHashesMatch(candidate: candidate, expected: normalized)
        }
        guard matches.count == 1, let checkpoint = matches.first else {
            return .pruned(hash: normalized)
        }
        return .verified(DeepReturnCheckpointSummary(checkpoint: checkpoint, diff: diff))
    }

    /// Classifies a Board card fetch error into deleted (404) vs backend unavailable.
    /// Per `docs/board.md` §1/§8, HTTP 404 with "Plugin not found" means the kanban plugin is off
    /// (backend unavailable for Board verification), not that the card was deleted.
    public static func classifyBoardError(_ error: any Error, cardID: String) -> DeepReturnBoardLookup {
        if let failure = error as? BackendClient.Failure {
            if case .http(404, let message) = failure {
                let isPluginOff = message?.localizedCaseInsensitiveContains("plugin not found") == true
                if !isPluginOff {
                    return .deleted(cardID: cardID)
                }
            }
            return .unavailable(cardID: cardID, reason: failure.errorDescription)
        }
        return .unavailable(cardID: cardID, reason: nil)
    }

    /// Classifies a checkpoint fetch error into pruned vs unavailable (`docs/checkpoints.md`).
    ///
    /// Only Hermes's checkpoint-specific refusals mean the checkpoint is gone: the session
    /// authority's `invalid_checkpoint` and the checkpoint manager's "Checkpoint '<hash>' not found".
    /// A 4001/4007 "session not found" means the chat's live session is gone, not the checkpoint,
    /// so it stays unavailable (Retry re-resumes the session). A profile refusal stays unavailable
    /// too, worded plainly: the link's own gateway and profile already matched the active chat, so
    /// the app neither switches nor offers a switch on the gateway's word. No raw code is shown.
    public static func classifyCheckpointError(_ error: any Error, hash: String) -> DeepReturnCheckpointLookup {
        if let rpc = error as? GatewayRPCError {
            if isCheckpointGoneMessage(rpc.message) {
                return .pruned(hash: hash)
            }
            if isScopeRefusalError(rpc) {
                return .unavailable(hash: hash, reason: CheckpointFailure.plain("profile_mismatch"))
            }
            if isSessionNotFoundError(rpc) {
                return .unavailable(hash: hash, reason: sessionGoneReason)
            }
            if rpc.code == 4009 {
                return .unavailable(hash: hash, reason: rpc.errorDescription)
            }
            return .unavailable(hash: hash, reason: CheckpointFailure.plain(rpc.message))
        }
        if let checkpointFailure = error as? CheckpointFailure, case .refused(let reason) = checkpointFailure {
            if isCheckpointGoneMessage(reason) || reason == CheckpointFailure.plain("invalid_checkpoint") {
                return .pruned(hash: hash)
            }
            return .unavailable(hash: hash, reason: reason)
        }
        return .unavailable(hash: hash, reason: nil)
    }

    /// Whether a gateway RPC error represents a cross-profile permission/scope refusal
    /// (4001 with `profile_mismatch` or `permission_denied`, as reason or as message).
    public static func isScopeRefusalError(_ error: any Error) -> Bool {
        guard let rpc = error as? GatewayRPCError else { return false }
        let reason = rpc.refusalReason ?? rpc.message
        return reason == "profile_mismatch" || reason == "permission_denied"
    }

    /// Whether Hermes refused because the chat's live session is gone: the legacy dispatcher's 4001
    /// "session not found", the session authority's 4001 `not_found`, or a 4007 "session not found".
    public static func isSessionNotFoundError(_ error: any Error) -> Bool {
        guard let rpc = error as? GatewayRPCError else { return false }
        if rpc.isSessionNotFound { return true }
        return rpc.code == 4007 && rpc.message.localizedCaseInsensitiveContains("session not found")
    }

    private static let sessionGoneReason = "This chat's live session ended on the gateway. Retry to reconnect it."

    /// Hermes's own wording for a checkpoint that's gone: `invalid_checkpoint` (session authority)
    /// or "Checkpoint '<hash>' not found" (`tools/checkpoint_manager.py`). Never "session not found".
    private static func isCheckpointGoneMessage(_ message: String) -> Bool {
        if message == "invalid_checkpoint" { return true }
        return message.hasPrefix("Checkpoint '") && message.hasSuffix("' not found")
    }

    // MARK: Pure synchronous validation

    /// Revalidates `link` against `activeScope`, turn snapshot, backend state, and explicit ID
    /// lookups. Pure and deterministic — all invariants are enforced even if a caller supplies
    /// mismatched or unrequested lookup payloads.
    public static func validate(
        link: DeepReturnLink,
        activeScope: DeepReturnScope,
        requestedGatewayName: String? = nil,
        canExplicitlySwitch: Bool = true,
        turn: DeepReturnTurnSnapshot?,
        anchor: DeepReturnAnchor? = nil,
        backend: DeepReturnBackendState = .available,
        boardCard: DeepReturnBoardLookup = .unlinked,
        checkpoint: DeepReturnCheckpointLookup = .unlinked,
        gatewayOnline: Bool = true
    ) -> DeepReturnValidationOutcome {
        // 1. Strict gateway + profile scope check first: never switch silently.
        let gatewayDiffers = link.gatewayID != activeScope.gatewayID
        let profileDiffers = link.profile != activeScope.profile
        if gatewayDiffers || profileDiffers {
            let kind: DeepReturnScopeMismatch.Kind = switch (gatewayDiffers, profileDiffers) {
            case (true, true): .gatewayAndProfile
            case (true, false): .gateway
            case (false, true): .profile
            case (false, false): .profile
            }
            return .refusedScopeMismatch(DeepReturnScopeMismatch(
                link: link,
                kind: kind,
                requestedGatewayName: requestedGatewayName,
                activeScope: activeScope,
                canExplicitlySwitch: canExplicitlySwitch
            ))
        }

        // 2. Verify exact turn + session identity (never fall back to title matching).
        guard link.hasValidTurnIdentity else {
            return .missingTurn(DeepReturnMissingTurn(link: link, scope: activeScope))
        }

        let matchedTurn: DeepReturnTurnSnapshot?
        if let turn, turn.turnID == link.turnID, turn.sessionID == link.sessionID {
            matchedTurn = turn
        } else {
            matchedTurn = nil
        }

        guard let matchedTurn else {
            if case .unavailable(let reason) = backend {
                return .backendUnavailable(DeepReturnBackendUnavailable(
                    link: link,
                    scope: activeScope,
                    reason: reason,
                    revalidationBar: nil,
                    turn: nil,
                    inspectorReview: nil,
                    isTranscriptReadable: false
                ))
            }
            return .missingTurn(DeepReturnMissingTurn(link: link, scope: activeScope))
        }

        let verifiedTurn = DeepReturnVerifiedTurn(snapshot: matchedTurn)
        let inspectorStep = DeepReturnInspectorStep(turn: verifiedTurn, requestedFilePath: link.filePath)
        let bar = DeepReturnRevalidationBar(scope: activeScope, link: link, anchor: anchor)

        // 3. Enforce explicit-ID invariant: ignore any Board card or checkpoint whose explicit ID
        // was not recorded on `link` or does not match `link`'s ID exactly.
        let sanitizedBoard: DeepReturnBoardLookup = sanitizeBoardLookup(boardCard, expectedID: link.boardCardID)
        let sanitizedCheckpoint: DeepReturnCheckpointLookup = sanitizeCheckpointLookup(checkpoint, expectedHash: link.checkpointHash)

        // 4. Backend unavailable when explicit links (or a backend-only target) need verification.
        if case .unavailable(let reason) = backend, link.requiresBackendVerification {
            return .backendUnavailable(DeepReturnBackendUnavailable(
                link: link,
                scope: activeScope,
                reason: reason,
                revalidationBar: bar,
                turn: verifiedTurn,
                inspectorReview: inspectorStep,
                isTranscriptReadable: matchedTurn.isTranscriptReadable
            ))
        }

        if case .unavailable(_, let reason) = sanitizedBoard {
            return .backendUnavailable(DeepReturnBackendUnavailable(
                link: link,
                scope: activeScope,
                reason: reason,
                revalidationBar: bar,
                turn: verifiedTurn,
                inspectorReview: inspectorStep,
                isTranscriptReadable: matchedTurn.isTranscriptReadable
            ))
        }

        if case .unavailable(_, let reason) = sanitizedCheckpoint {
            return .backendUnavailable(DeepReturnBackendUnavailable(
                link: link,
                scope: activeScope,
                reason: reason,
                revalidationBar: bar,
                turn: verifiedTurn,
                inspectorReview: inspectorStep,
                isTranscriptReadable: matchedTurn.isTranscriptReadable
            ))
        }

        // Extract verified or pruned checkpoint metadata.
        let verifiedCheckpoint: DeepReturnCheckpointSummary?
        let prunedHash: String?
        switch sanitizedCheckpoint {
        case .verified(let summary):
            verifiedCheckpoint = summary
            prunedHash = nil
        case .pruned(let hash):
            verifiedCheckpoint = nil
            prunedHash = hash
        case .unlinked, .unavailable:
            verifiedCheckpoint = nil
            prunedHash = nil
        }

        let restoreConfirmation = verifiedCheckpoint.map { summary in
            DeepReturnCheckpointRestoreConfirmation(
                checkpoint: summary,
                gatewayName: activeScope.gatewayName,
                turnNumber: verifiedTurn.turnNumber ?? link.turnNumber,
                fallbackAffectedFiles: verifiedTurn.changedFiles,
                turnIsRunning: verifiedTurn.isRunning,
                gatewayOnline: gatewayOnline && backend == .available
            )
        }

        // 5. Explicit deleted Board card (404) preserves Turn N and its diff access.
        if case .deleted(let cardID) = sanitizedBoard {
            return .missingBoardCard(DeepReturnMissingBoardCard(
                link: link,
                scope: activeScope,
                cardID: cardID,
                revalidationBar: bar,
                turn: verifiedTurn,
                inspectorReview: inspectorStep,
                checkpoint: verifiedCheckpoint,
                restoreConfirmation: restoreConfirmation
            ))
        }

        let verifiedBoardCard: DeepReturnBoardCardSummary?
        if case .verified(let summary) = sanitizedBoard {
            verifiedBoardCard = summary
        } else {
            verifiedBoardCard = nil
        }

        return .verified(DeepReturnVerifiedChain(
            link: link,
            scope: activeScope,
            revalidationBar: bar,
            turn: verifiedTurn,
            inspectorReview: inspectorStep,
            boardCard: verifiedBoardCard,
            checkpoint: verifiedCheckpoint,
            prunedCheckpointHash: prunedHash,
            restoreConfirmation: restoreConfirmation
        ))
    }

    // MARK: Async live revalidation

    /// Revalidates `link` against live gateway/backend lookups, obeying the same strict invariants:
    /// - Returns `.refusedScopeMismatch` immediately without issuing any Board or checkpoint call.
    /// - Queries Board card ONLY when `link.boardCardID != nil`.
    /// - Queries checkpoints ONLY when `link.checkpointHash != nil`.
    public static func revalidate(
        link: DeepReturnLink,
        activeScope: DeepReturnScope,
        requestedGatewayName: String? = nil,
        canExplicitlySwitch: Bool = true,
        turn: DeepReturnTurnSnapshot?,
        anchor: DeepReturnAnchor? = nil,
        gatewayOnline: Bool = true,
        backendAvailable: Bool = true,
        fetchBoardCard: (@Sendable (_ cardID: String, _ boardSlug: String?) async throws -> BoardCardDetail)? = nil,
        fetchCheckpointList: (@Sendable () async throws -> CheckpointList)? = nil,
        fetchCheckpointDiff: (@Sendable (_ hash: String) async throws -> CheckpointDiff)? = nil
    ) async -> DeepReturnValidationOutcome {
        // Scope mismatch short-circuits before any I/O so no cross-profile/cross-gateway probe occurs.
        if link.gatewayID != activeScope.gatewayID || link.profile != activeScope.profile {
            return validate(
                link: link,
                activeScope: activeScope,
                requestedGatewayName: requestedGatewayName,
                canExplicitlySwitch: canExplicitlySwitch,
                turn: turn,
                anchor: anchor,
                backend: backendAvailable ? .available : .unavailable(),
                gatewayOnline: gatewayOnline
            )
        }

        guard backendAvailable else {
            return validate(
                link: link,
                activeScope: activeScope,
                requestedGatewayName: requestedGatewayName,
                canExplicitlySwitch: canExplicitlySwitch,
                turn: turn,
                anchor: anchor,
                backend: .unavailable(),
                gatewayOnline: gatewayOnline
            )
        }

        // Only look up an explicit Board card ID when recorded on the link.
        let boardLookup: DeepReturnBoardLookup
        if let cardID = link.boardCardID {
            if let fetchBoardCard {
                boardLookup = await lookupBoardCard(id: cardID, boardSlug: link.boardSlug, fetch: fetchBoardCard)
            } else {
                boardLookup = .unavailable(cardID: cardID, reason: nil)
            }
        } else {
            boardLookup = .unlinked
        }

        // Only look up an explicit checkpoint hash when recorded on the link.
        let checkpointLookup: DeepReturnCheckpointLookup
        if let hash = link.checkpointHash {
            if let fetchCheckpointList {
                checkpointLookup = await lookupCheckpoint(
                    hash: hash,
                    fetchList: fetchCheckpointList,
                    fetchDiff: fetchCheckpointDiff
                )
            } else {
                checkpointLookup = .unavailable(hash: hash, reason: nil)
            }
        } else {
            checkpointLookup = .unlinked
        }

        return validate(
            link: link,
            activeScope: activeScope,
            requestedGatewayName: requestedGatewayName,
            canExplicitlySwitch: canExplicitlySwitch,
            turn: turn,
            anchor: anchor,
            backend: .available,
            boardCard: boardLookup,
            checkpoint: checkpointLookup,
            gatewayOnline: gatewayOnline
        )
    }

    // MARK: Private helpers

    private static func sanitizeBoardLookup(_ lookup: DeepReturnBoardLookup, expectedID: String?) -> DeepReturnBoardLookup {
        guard let expectedID else { return .unlinked }
        switch lookup {
        case .unlinked:
            return .unlinked
        case .verified(let summary):
            // Never accept a card whose ID differs from the explicit linked ID.
            return summary.id == expectedID ? .verified(summary) : .unlinked
        case .deleted(let cardID):
            return cardID == expectedID ? .deleted(cardID: cardID) : .unlinked
        case .unavailable(let cardID, let reason):
            return cardID == expectedID ? .unavailable(cardID: cardID, reason: reason) : .unlinked
        }
    }

    private static func checkpointHashesMatch(candidate: String, expected: String) -> Bool {
        if candidate == expected { return true }
        return expected.count < candidate.count && candidate.hasPrefix(expected)
    }

    private static func sanitizeCheckpointLookup(_ lookup: DeepReturnCheckpointLookup, expectedHash: String?) -> DeepReturnCheckpointLookup {
        guard let expectedHash else { return .unlinked }
        switch lookup {
        case .unlinked:
            return .unlinked
        case .verified(let summary):
            guard let candidate = DeepReturnLink.normalizeCheckpointHash(summary.hash),
                  checkpointHashesMatch(candidate: candidate, expected: expectedHash)
            else { return .unlinked }
            return .verified(summary)
        case .pruned(let hash):
            guard let candidate = DeepReturnLink.normalizeCheckpointHash(hash),
                  checkpointHashesMatch(candidate: candidate, expected: expectedHash) || candidate == expectedHash
            else { return .unlinked }
            return .pruned(hash: expectedHash)
        case .unavailable(let hash, let reason):
            guard let candidate = DeepReturnLink.normalizeCheckpointHash(hash),
                  checkpointHashesMatch(candidate: candidate, expected: expectedHash) || candidate == expectedHash
            else { return .unlinked }
            return .unavailable(hash: expectedHash, reason: reason)
        }
    }

    private static func lookupBoardCard(
        id: String,
        boardSlug: String?,
        fetch: @Sendable (_ cardID: String, _ boardSlug: String?) async throws -> BoardCardDetail
    ) async -> DeepReturnBoardLookup {
        let outcome = await Result.awaiting { try await fetch(id, boardSlug) }
        switch outcome {
        case .success(let detail):
            guard detail.card.id == id else { return .deleted(cardID: id) }
            return .verified(DeepReturnBoardCardSummary(detail: detail, boardSlug: boardSlug))
        case .failure(let error):
            return classifyBoardError(error, cardID: id)
        }
    }

    private static func lookupCheckpoint(
        hash: String,
        fetchList: @Sendable () async throws -> CheckpointList,
        fetchDiff: (@Sendable (_ hash: String) async throws -> CheckpointDiff)?
    ) async -> DeepReturnCheckpointLookup {
        let listOutcome = await Result.awaiting { try await fetchList() }
        switch listOutcome {
        case .failure(let error):
            return classifyCheckpointError(error, hash: hash)
        case .success(let list):
            guard list.enabled else { return .pruned(hash: hash) }
            let matches = list.checkpoints.filter { checkpoint in
                guard let candidate = DeepReturnLink.normalizeCheckpointHash(checkpoint.hash) else { return false }
                return checkpointHashesMatch(candidate: candidate, expected: hash)
            }
            guard matches.count == 1, let matched = matches.first else {
                return .pruned(hash: hash)
            }
            var diff: CheckpointDiff?
            if let fetchDiff {
                let diffOutcome = await Result.awaiting { try await fetchDiff(matched.hash) }
                if case .success(let loaded) = diffOutcome {
                    diff = loaded
                }
            }
            return .verified(DeepReturnCheckpointSummary(checkpoint: matched, diff: diff))
        }
    }
}
