import Foundation

/// Which UTF-16 coordinate space a composer range or caret offset refers to
/// (`docs/commands-and-references.md` §4, `PillTextView`).
public enum ComposerOffsetSpace: Hashable, Sendable {
    /// UTF-16 offsets into ``MessageParts/body``, where inline references appear in their plain
    /// form (`@ada`, `@file:Sources/App.swift`).
    case bodyUTF16
    /// UTF-16 offsets into the composer's text storage, where a leading command pill and each
    /// valid ``MessageReference`` occupies 1 UTF-16 code unit for its attachment character.
    case editorStorageUTF16
}

/// Pure bidirectional UTF-16 coordinate map between ``MessageParts/body`` and `PillTextView`'s
/// attachment-compressed text storage.
public struct ComposerOffsetMap: Equatable, Sendable {
    public let commandPrefixLength: Int
    public let bodyLength: Int
    public let editorLength: Int
    public let validReferences: [MessageReference]

    public init(parts: MessageParts) {
        let valid = MessageParts.valid(parts.references, in: parts.body)
        let prefix = parts.command == nil ? 0 : 1
        let bLen = parts.body.utf16.count
        let compression = valid.reduce(0) { $0 + ($1.length - 1) }
        self.commandPrefixLength = prefix
        self.bodyLength = bLen
        self.editorLength = prefix + bLen - compression
        self.validReferences = valid
    }

    /// Maps an editor storage UTF-16 offset to its ``MessageParts/body`` UTF-16 offset.
    /// Returns `nil` when `editorLocation` is out of bounds or precedes a leading command pill.
    public func bodyLocation(fromEditor editorLocation: Int) -> Int? {
        guard editorLocation >= commandPrefixLength, editorLocation <= editorLength else { return nil }
        let pos = editorLocation - commandPrefixLength
        var storageCursor = 0
        var bodyCursor = 0
        for reference in validReferences {
            let textLen = reference.location - bodyCursor
            if pos <= storageCursor + textLen {
                return bodyCursor + (pos - storageCursor)
            }
            storageCursor += textLen + 1
            bodyCursor = reference.location + reference.length
        }
        let trailingLen = bodyLength - bodyCursor
        guard pos <= storageCursor + trailingLen else { return nil }
        return bodyCursor + (pos - storageCursor)
    }

    /// Maps a ``MessageParts/body`` UTF-16 offset to its editor storage UTF-16 offset.
    /// Returns `nil` when `bodyLocation` is out of bounds or falls strictly inside a reference pill.
    public func editorLocation(fromBody bodyLocation: Int) -> Int? {
        guard bodyLocation >= 0, bodyLocation <= bodyLength else { return nil }
        var storageCursor = 0
        var bodyCursor = 0
        for reference in validReferences {
            if bodyLocation <= reference.location {
                return commandPrefixLength + storageCursor + (bodyLocation - bodyCursor)
            }
            if bodyLocation < reference.location + reference.length {
                return nil
            }
            storageCursor += (reference.location - bodyCursor) + 1
            bodyCursor = reference.location + reference.length
        }
        return commandPrefixLength + storageCursor + (bodyLocation - bodyCursor)
    }

    /// Maps a ``MessageParts/body`` UTF-16 offset to the nearest valid editor storage offset,
    /// clamping out-of-bounds values and snapping offsets inside a reference to its trailing edge.
    public func nearestEditorLocation(fromBody bodyLocation: Int) -> Int {
        let clamped = min(max(0, bodyLocation), bodyLength)
        var storageCursor = 0
        var bodyCursor = 0
        for reference in validReferences {
            if clamped <= reference.location {
                return commandPrefixLength + storageCursor + (clamped - bodyCursor)
            }
            storageCursor += (reference.location - bodyCursor) + 1
            bodyCursor = reference.location + reference.length
            if clamped <= bodyCursor {
                return commandPrefixLength + storageCursor
            }
        }
        return commandPrefixLength + storageCursor + (clamped - bodyCursor)
    }

    /// Maps an editor storage UTF-16 range that lies strictly within plain text (never overlapping
    /// a command pill or any ``MessageReference`` attachment) into ``MessageParts/body`` UTF-16.
    public func bodyPlainTextRange(fromEditor editorRange: NSRange) -> NSRange? {
        guard editorRange.location >= commandPrefixLength,
              editorRange.length >= 0,
              editorRange.location + editorRange.length <= editorLength else {
            return nil
        }
        if editorRange.length == 0 {
            return bodyLocation(fromEditor: editorRange.location).map { NSRange(location: $0, length: 0) }
        }
        let sStart = editorRange.location - commandPrefixLength
        let sEnd = sStart + editorRange.length
        var storageCursor = 0
        var bodyCursor = 0
        for reference in validReferences {
            let textLen = reference.location - bodyCursor
            let textEnd = storageCursor + textLen
            if sStart >= storageCursor && sEnd <= textEnd {
                return NSRange(location: bodyCursor + (sStart - storageCursor), length: editorRange.length)
            }
            if sStart < textEnd + 1 && sEnd > textEnd {
                return nil
            }
            storageCursor = textEnd + 1
            bodyCursor = reference.location + reference.length
        }
        let trailingEnd = storageCursor + (bodyLength - bodyCursor)
        guard sStart >= storageCursor && sEnd <= trailingEnd else { return nil }
        return NSRange(location: bodyCursor + (sStart - storageCursor), length: editorRange.length)
    }

    /// Maps a ``MessageParts/body`` UTF-16 range that lies strictly within plain text (never
    /// overlapping any ``MessageReference``) into editor storage UTF-16.
    public func editorPlainTextRange(fromBody bodyRange: NSRange) -> NSRange? {
        guard bodyRange.location >= 0,
              bodyRange.length >= 0,
              bodyRange.location + bodyRange.length <= bodyLength else {
            return nil
        }
        if bodyRange.length == 0 {
            return editorLocation(fromBody: bodyRange.location).map { NSRange(location: $0, length: 0) }
        }
        let bStart = bodyRange.location
        let bEnd = bStart + bodyRange.length
        var storageCursor = 0
        var bodyCursor = 0
        for reference in validReferences {
            if bStart >= bodyCursor && bEnd <= reference.location {
                return NSRange(
                    location: commandPrefixLength + storageCursor + (bStart - bodyCursor),
                    length: bodyRange.length
                )
            }
            if bStart < reference.location + reference.length && bEnd > reference.location {
                return nil
            }
            storageCursor += (reference.location - bodyCursor) + 1
            bodyCursor = reference.location + reference.length
        }
        guard bStart >= bodyCursor && bEnd <= bodyLength else { return nil }
        return NSRange(
            location: commandPrefixLength + storageCursor + (bStart - bodyCursor),
            length: bodyRange.length
        )
    }

    /// Maps an arbitrary editor storage range (such as active IME marked text) into
    /// ``MessageParts/body`` UTF-16 for overlap checks, expanding across any overlapped reference.
    public func bodyOverlapRange(fromEditor editorRange: NSRange) -> NSRange? {
        guard editorRange.length > 0 else { return nil }
        let clampedStart = max(commandPrefixLength, editorRange.location)
        let clampedEnd = min(editorLength, editorRange.location + editorRange.length)
        guard clampedEnd > clampedStart,
              let bStart = bodyLocation(fromEditor: clampedStart),
              let bEnd = bodyLocation(fromEditor: clampedEnd),
              bEnd > bStart else {
            return nil
        }
        return NSRange(location: bStart, length: bEnd - bStart)
    }

    /// Maps an optional range in `space` into ``MessageParts/body`` UTF-16 for overlap checks.
    public func bodyOverlapRange(from range: NSRange?, in space: ComposerOffsetSpace) -> NSRange? {
        guard let range, range.length > 0 else { return nil }
        switch space {
        case .bodyUTF16:
            let clampedStart = max(0, range.location)
            let clampedEnd = min(bodyLength, range.location + range.length)
            guard clampedEnd > clampedStart else { return nil }
            return NSRange(location: clampedStart, length: clampedEnd - clampedStart)
        case .editorStorageUTF16:
            return bodyOverlapRange(fromEditor: range)
        }
    }
}

/// A `/skill` query token typed at the start of a message or mid-sentence (`docs/polish-wave1.md` §1B).
public struct SkillSlashQuery: Hashable, Sendable {
    /// Text typed after the leading `/` (empty right after typing `/`).
    public var query: String
    /// Full UTF-16 range of `/query` in ``offsetSpace``, including the leading `/`.
    public var rangeUTF16: NSRange
    /// Caret location in UTF-16 code units at the end of the query, in ``offsetSpace``.
    public var caretUTF16: Int
    /// Coordinate space of ``rangeUTF16`` and ``caretUTF16``.
    public var offsetSpace: ComposerOffsetSpace

    /// Exact literal token in the draft (`"/query"`).
    public var rawToken: String { "/" + query }

    public init(
        query: String,
        rangeUTF16: NSRange,
        caretUTF16: Int,
        offsetSpace: ComposerOffsetSpace = .bodyUTF16
    ) {
        self.query = query
        self.rangeUTF16 = rangeUTF16
        self.caretUTF16 = caretUTF16
        self.offsetSpace = offsetSpace
    }

    /// Detects a `/query` token ending at `caretUTF16` in plain text (``ComposerOffsetSpace/bodyUTF16``).
    /// Returns `nil` for URLs, file paths like `/usr/bin`, or whenever the candidate range overlaps
    /// active IME marked text.
    public static func detect(in text: String, caretUTF16: Int, markedRangeUTF16: NSRange? = nil) -> SkillSlashQuery? {
        detect(
            in: MessageParts(body: text),
            caretUTF16: caretUTF16,
            offsetSpace: .bodyUTF16,
            markedRangeUTF16: markedRangeUTF16
        )
    }

    /// Detects a `/query` token ending at `caretUTF16` in `parts` using `offsetSpace` (for both
    /// `bodyUTF16` and `editorStorageUTF16`), returning `nil` in command mode, inside reference
    /// pills, for URLs/paths, or when overlapping active IME marked text.
    public static func detect(
        in parts: MessageParts,
        caretUTF16: Int,
        offsetSpace: ComposerOffsetSpace = .bodyUTF16,
        markedRangeUTF16: NSRange? = nil
    ) -> SkillSlashQuery? {
        guard parts.command == nil else { return nil }
        let map = ComposerOffsetMap(parts: parts)
        let bodyCaret: Int
        switch offsetSpace {
        case .bodyUTF16:
            guard caretUTF16 >= 0, caretUTF16 <= map.bodyLength else { return nil }
            bodyCaret = caretUTF16
        case .editorStorageUTF16:
            guard let mapped = map.bodyLocation(fromEditor: caretUTF16) else { return nil }
            bodyCaret = mapped
        }

        let bodyMarked = map.bodyOverlapRange(from: markedRangeUTF16, in: offsetSpace)
        let text = parts.body
        let utf16 = text.utf16
        let caretIndexUTF16 = utf16.index(utf16.startIndex, offsetBy: bodyCaret)
        guard let caretIndex = caretIndexUTF16.samePosition(in: text),
              hasValidTrailingBoundary(at: caretIndex, in: text) else { return nil }

        var scan = caretIndex
        while scan > text.startIndex {
            let previous = text.index(before: scan)
            let ch = text[previous]
            if ch == "/" {
                let startUTF16 = utf16.distance(from: utf16.startIndex, to: previous.samePosition(in: utf16) ?? utf16.startIndex)
                let bodyRange = NSRange(location: startUTF16, length: bodyCaret - startUTF16)
                guard hasValidLeadingBoundary(at: previous, offsetUTF16: startUTF16, in: text, validReferences: map.validReferences) else {
                    return nil
                }
                guard map.editorPlainTextRange(fromBody: bodyRange) != nil else { return nil }
                if let marked = bodyMarked, SkillTrayInsertion.rangesOverlap(bodyRange, marked) {
                    return nil
                }
                let queryStart = text.index(after: previous)
                let queryText = String(text[queryStart..<caretIndex])
                switch offsetSpace {
                case .bodyUTF16:
                    return SkillSlashQuery(
                        query: queryText,
                        rangeUTF16: bodyRange,
                        caretUTF16: bodyCaret,
                        offsetSpace: .bodyUTF16
                    )
                case .editorStorageUTF16:
                    guard let editorRange = map.editorPlainTextRange(fromBody: bodyRange) else { return nil }
                    return SkillSlashQuery(
                        query: queryText,
                        rangeUTF16: editorRange,
                        caretUTF16: editorRange.location + editorRange.length,
                        offsetSpace: .editorStorageUTF16
                    )
                }
            }
            guard isSkillNameCharacter(ch) else { return nil }
            scan = previous
        }
        return nil
    }

    static func hasValidLeadingBoundary(
        at slashIndex: String.Index,
        offsetUTF16: Int,
        in text: String,
        validReferences: [MessageReference]
    ) -> Bool {
        if slashIndex == text.startIndex { return true }
        if validReferences.contains(where: { $0.location + $0.length == offsetUTF16 }) { return true }
        let beforeSlash = text[text.index(before: slashIndex)]
        return beforeSlash.isWhitespace || beforeSlash.isNewline || "([{\"'“‘".contains(beforeSlash)
    }

    static func hasValidTrailingBoundary(at endIndex: String.Index, in text: String) -> Bool {
        guard endIndex < text.endIndex else { return true }
        let after = text[endIndex]
        if after == "/" { return false }
        if after == "." || after == ":" {
            // Allow standalone closing punctuation (`"Check /git."`, `"Check /git: please"`,
            // `"(/git.)"`) while protecting longer dotted/colon-qualified names and paths
            // (`"/git.pr"`, `"/git:review"`, `"/git./bin"`, `"/git://host"`).
            let nextIndex = text.index(after: endIndex)
            guard nextIndex < text.endIndex else { return true }
            let next = text[nextIndex]
            return next.isWhitespace || next.isNewline || ")]}\"'”’".contains(next)
        }
        return !isSkillNameCharacter(after)
    }

    static func isSkillNameCharacter(_ ch: Character) -> Bool {
        ch.isLetter || ch.isNumber || "-_:.".contains(ch)
    }
}

/// A skill row the person can attempt to attach to the whole-message tray.
public struct SkillTrayCandidate: Hashable, Sendable {
    public var name: String
    /// Plain-language reason the skill cannot be attached right now (`nil` when available).
    public var unavailableReason: String?

    public var isAvailable: Bool { unavailableReason == nil }

    public init(name: String, unavailableReason: String? = nil) {
        self.name = MessageParts.canonicalSkillName(name)
        let trimmed = unavailableReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.unavailableReason = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public init(skill: Skill, unavailableReason: String? = nil) {
        let reason = unavailableReason ?? (skill.isEnabled ? nil : String(localized: "Unavailable · turned off in Skills."))
        self.init(name: skill.name, unavailableReason: reason)
    }

    public init(catalogSkill: SlashCommandCatalog.Skill, unavailableReason: String? = nil) {
        self.init(name: catalogSkill.name, unavailableReason: unavailableReason)
    }
}

/// Inline feedback notice displayed quietly between the whole-message skill tray and the input
/// (`blocks/polish-composer.elyx` `skillTrayNotice`, `skillTrayNoticeLimit`, `skillTrayNoticeFollowUp`).
public struct SkillTrayNotice: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case duplicate
        case limitReached
        case unavailable
        case followUpSendNext
    }

    public enum Tone: Hashable, Sendable {
        case standard
        case caution
    }

    public var kind: Kind
    public var tone: Tone
    public var symbol: String
    public var message: String

    public init(kind: Kind, tone: Tone, symbol: String, message: String) {
        self.kind = kind
        self.tone = tone
        self.symbol = symbol
        self.message = message
    }
}

/// Caret-to-chip arrival event emitted when a skill lands in the whole-message tray
/// (`blocks/polish-composer.elyx` `skillArrivalCue`, `skillChipArrived`, `docs/polish-wave1.md` §1B).
public struct SkillArrivalCue: Hashable, Sendable {
    /// Inline caret confirmation badge duration (`240 ms` fade-up in the motion contract).
    public static let caretCueDuration: Duration = .milliseconds(240)
    /// Newly landed tray chip `1.5 pt ink` arrival highlight duration (`400 ms`).
    public static let chipHighlightDuration: Duration = .milliseconds(400)

    public var skillName: String
    /// UTF-16 caret location in ``offsetSpace`` where the `/query` was removed, or `nil` when
    /// added outside inline text or when removal was skipped.
    public var caretUTF16Location: Int?
    /// Coordinate space of ``caretUTF16Location``.
    public var offsetSpace: ComposerOffsetSpace
    public var skillCount: Int
    public var maxSkills: Int
    public var caretCueLabel: String
    public var voiceOverAnnouncement: String
    public var ax5BannerText: String

    public init(
        skillName: String,
        caretUTF16Location: Int?,
        offsetSpace: ComposerOffsetSpace = .bodyUTF16,
        skillCount: Int,
        maxSkills: Int = MessageParts.maxSkills,
        caretCueLabel: String = String(localized: "Added to message"),
        voiceOverAnnouncement: String = String(localized: "Skill added to message")
    ) {
        self.skillName = skillName
        self.caretUTF16Location = caretUTF16Location
        self.offsetSpace = offsetSpace
        self.skillCount = skillCount
        self.maxSkills = maxSkills
        self.caretCueLabel = caretCueLabel
        self.voiceOverAnnouncement = voiceOverAnnouncement
        self.ax5BannerText = String(localized: "Skill added to message (\(skillCount) of \(maxSkills))")
    }

    /// Under Reduce Motion the chip appears statically in the tray with no caret flight.
    public func showsCaretFlight(reduceMotion: Bool) -> Bool {
        !reduceMotion && caretUTF16Location != nil
    }
}

/// Explicit acknowledgment emitted when whole-message skills are attached while a turn runs
/// (`blocks/polish-composer.elyx` `skillTrayNoticeFollowUp`): skills cannot steer mid-step, so
/// Hermes sends them as `Send Next` when the running reply finishes rather than dropping them.
public struct SkillFollowUpAcknowledgment: Hashable, Sendable {
    public var routedIntent: ComposerBusySendIntent
    public var requestedIntent: ComposerBusySendIntent?
    public var notice: SkillTrayNotice

    public init(routedIntent: ComposerBusySendIntent = .sendNext, requestedIntent: ComposerBusySendIntent?, notice: SkillTrayNotice) {
        self.routedIntent = routedIntent
        self.requestedIntent = requestedIntent
        self.notice = notice
    }
}

/// Pure whole-message skill tray insertion, removal, and caret-to-chip arrival resolution
/// (`docs/polish-wave1.md` §1B, `MessageParts.maxSkills == 5`).
public enum SkillTrayInsertion {
    public struct RemovalRanges: Hashable, Sendable {
        /// Exact UTF-16 range removed from ``MessageParts/body``.
        public var bodyUTF16: NSRange
        /// Matching UTF-16 range to remove from `PillTextView`'s text storage.
        public var editorStorageUTF16: NSRange

        public init(bodyUTF16: NSRange, editorStorageUTF16: NSRange) {
            self.bodyUTF16 = bodyUTF16
            self.editorStorageUTF16 = editorStorageUTF16
        }

        public func range(in space: ComposerOffsetSpace) -> NSRange {
            switch space {
            case .bodyUTF16: bodyUTF16
            case .editorStorageUTF16: editorStorageUTF16
            }
        }
    }

    public struct Added: Hashable, Sendable {
        public var skill: String
        public var skills: [String]
        public var updatedBody: String
        public var updatedParts: MessageParts
        /// Exact UTF-16 range removed from ``MessageParts/body`` (`nil` when inserted without a
        /// valid query, when the query went stale, or when removal would touch IME marked text).
        public var bodyRemovalRangeUTF16: NSRange?
        /// Matching UTF-16 range to remove from `PillTextView`'s attachment-compressed text storage.
        public var editorRemovalRangeUTF16: NSRange?
        /// Resulting caret location in ``updatedParts``'s ``MessageParts/body`` UTF-16 coordinates.
        public var bodyCaretUTF16Location: Int
        /// Resulting caret location in `PillTextView`'s text storage UTF-16 coordinates.
        public var editorCaretUTF16Location: Int
        public var arrivalCue: SkillArrivalCue
        public var followUpAcknowledgment: SkillFollowUpAcknowledgment?

        public init(
            skill: String,
            skills: [String],
            updatedBody: String,
            updatedParts: MessageParts,
            bodyRemovalRangeUTF16: NSRange?,
            editorRemovalRangeUTF16: NSRange?,
            bodyCaretUTF16Location: Int,
            editorCaretUTF16Location: Int,
            arrivalCue: SkillArrivalCue,
            followUpAcknowledgment: SkillFollowUpAcknowledgment?
        ) {
            self.skill = skill
            self.skills = skills
            self.updatedBody = updatedBody
            self.updatedParts = updatedParts
            self.bodyRemovalRangeUTF16 = bodyRemovalRangeUTF16
            self.editorRemovalRangeUTF16 = editorRemovalRangeUTF16
            self.bodyCaretUTF16Location = bodyCaretUTF16Location
            self.editorCaretUTF16Location = editorCaretUTF16Location
            self.arrivalCue = arrivalCue
            self.followUpAcknowledgment = followUpAcknowledgment
        }

        public func removalRange(in space: ComposerOffsetSpace) -> NSRange? {
            switch space {
            case .bodyUTF16: bodyRemovalRangeUTF16
            case .editorStorageUTF16: editorRemovalRangeUTF16
            }
        }

        public func caretLocation(in space: ComposerOffsetSpace) -> Int {
            switch space {
            case .bodyUTF16: bodyCaretUTF16Location
            case .editorStorageUTF16: editorCaretUTF16Location
            }
        }
    }

    public enum Outcome: Hashable, Sendable {
        /// Skill added to the whole-message tray with validated removal ranges and arrival cue.
        case added(Added)
        /// Skill was already in the whole-message tray; quiet notice shown and draft kept intact.
        case duplicate(skill: String, skills: [String], notice: SkillTrayNotice)
        /// Whole-message tray already holds 5 skills; draft kept intact with limit notice.
        case limitReached(attemptedSkill: String, skills: [String], maxSkills: Int, notice: SkillTrayNotice)
        /// Skill cannot be attached right now (unavailable skill or command mode); draft kept intact.
        case unavailable(skill: String, reason: String, skills: [String], notice: SkillTrayNotice)
    }

    public struct Removal: Hashable, Sendable {
        public var removed: Bool
        public var removedSkill: String
        public var skills: [String]
        public var updatedParts: MessageParts
        public var followUpAcknowledgment: SkillFollowUpAcknowledgment?

        public init(
            removed: Bool,
            removedSkill: String,
            skills: [String],
            updatedParts: MessageParts,
            followUpAcknowledgment: SkillFollowUpAcknowledgment?
        ) {
            self.removed = removed
            self.removedSkill = removedSkill
            self.skills = skills
            self.updatedParts = updatedParts
            self.followUpAcknowledgment = followUpAcknowledgment
        }
    }

    /// Resolves attaching `candidate` to `parts`'s whole-message skill tray (up to
    /// `MessageParts.maxSkills`). Refuses attachment in command mode, revalidates `acceptedQuery`
    /// against `parts` before deleting any draft text, preserves inline pills, and never touches
    /// active IME marked text.
    public static func insert(
        _ candidate: SkillTrayCandidate,
        into parts: MessageParts,
        acceptedQuery: SkillSlashQuery? = nil,
        caretUTF16: Int? = nil,
        markedRangeUTF16: NSRange? = nil,
        offsetSpace: ComposerOffsetSpace? = nil,
        markedOffsetSpace: ComposerOffsetSpace? = nil,
        isTurnRunning: Bool = false,
        activeBusyIntent: ComposerBusySendIntent? = nil
    ) -> Outcome {
        let canonical = MessageParts.canonicalSkillName(candidate.name)

        // Commands and skills are mutually exclusive (`docs/commands-and-references.md` §2;
        // `MessageParts.plainText` serializes only the command when `command != nil`).
        if let command = parts.command {
            let reason = String(localized: "Skills can't be added to /\(command.name). Remove the command first.")
            let notice = SkillTrayNotice(
                kind: .unavailable,
                tone: .caution,
                symbol: "exclamationmark.triangle",
                message: reason
            )
            return .unavailable(skill: canonical, reason: reason, skills: parts.skills, notice: notice)
        }

        if let reason = candidate.unavailableReason {
            let notice = SkillTrayNotice(
                kind: .unavailable,
                tone: .caution,
                symbol: "exclamationmark.triangle",
                message: reason
            )
            return .unavailable(skill: canonical, reason: reason, skills: parts.skills, notice: notice)
        }

        if canonical.isEmpty {
            let reason = String(localized: "Unavailable · skill name is empty.")
            let notice = SkillTrayNotice(
                kind: .unavailable,
                tone: .caution,
                symbol: "exclamationmark.triangle",
                message: reason
            )
            return .unavailable(skill: canonical, reason: reason, skills: parts.skills, notice: notice)
        }

        if parts.containsSkill(canonical) {
            let notice = SkillTrayNotice(
                kind: .duplicate,
                tone: .standard,
                symbol: "info.circle",
                message: String(localized: "Already added to this message · up to \(MessageParts.maxSkills) skills per message.")
            )
            return .duplicate(skill: canonical, skills: parts.skills, notice: notice)
        }

        if parts.isAtSkillLimit {
            let notice = SkillTrayNotice(
                kind: .limitReached,
                tone: .caution,
                symbol: "exclamationmark.triangle",
                message: String(localized: "\(MessageParts.maxSkills) skills max per message. Remove one to add another.")
            )
            return .limitReached(attemptedSkill: canonical, skills: parts.skills, maxSkills: MessageParts.maxSkills, notice: notice)
        }

        let map = ComposerOffsetMap(parts: parts)
        let resolvedSpace = offsetSpace ?? acceptedQuery?.offsetSpace ?? .bodyUTF16
        let resolvedMarkedSpace = markedOffsetSpace ?? resolvedSpace

        var updatedParts = parts.addingSkill(canonical)
        let bodyRemoval: NSRange?
        let editorRemoval: NSRange?
        let bodyCaret: Int
        let editorCaret: Int

        if let acceptedQuery,
           let ranges = removalRanges(
               for: acceptedQuery,
               in: parts,
               map: map,
               markedRangeUTF16: markedRangeUTF16,
               markedOffsetSpace: resolvedMarkedSpace
           ),
           let stripped = updatedParts.removingBodyUTF16Range(ranges.bodyUTF16) {
            updatedParts = stripped
            bodyRemoval = ranges.bodyUTF16
            editorRemoval = ranges.editorStorageUTF16
            bodyCaret = ranges.bodyUTF16.location
            editorCaret = ranges.editorStorageUTF16.location
        } else {
            bodyRemoval = nil
            editorRemoval = nil
            switch resolvedSpace {
            case .bodyUTF16:
                bodyCaret = min(max(0, caretUTF16 ?? map.bodyLength), map.bodyLength)
                editorCaret = map.nearestEditorLocation(fromBody: bodyCaret)
            case .editorStorageUTF16:
                let clampedEditor = min(max(map.commandPrefixLength, caretUTF16 ?? map.editorLength), map.editorLength)
                editorCaret = clampedEditor
                bodyCaret = map.bodyLocation(fromEditor: clampedEditor) ?? map.bodyLength
            }
        }

        let arrivalCaretLocation: Int? = {
            guard bodyRemoval != nil, editorRemoval != nil else { return nil }
            switch resolvedSpace {
            case .bodyUTF16: return bodyCaret
            case .editorStorageUTF16: return editorCaret
            }
        }()

        let arrivalCue = SkillArrivalCue(
            skillName: canonical,
            caretUTF16Location: arrivalCaretLocation,
            offsetSpace: resolvedSpace,
            skillCount: updatedParts.skills.count,
            maxSkills: MessageParts.maxSkills
        )
        let followUpAck = followUpAcknowledgment(
            skills: updatedParts.skills,
            isTurnRunning: isTurnRunning,
            activeBusyIntent: activeBusyIntent
        )

        return .added(Added(
            skill: canonical,
            skills: updatedParts.skills,
            updatedBody: updatedParts.body,
            updatedParts: updatedParts,
            bodyRemovalRangeUTF16: bodyRemoval,
            editorRemovalRangeUTF16: editorRemoval,
            bodyCaretUTF16Location: bodyCaret,
            editorCaretUTF16Location: editorCaret,
            arrivalCue: arrivalCue,
            followUpAcknowledgment: followUpAck
        ))
    }

    /// Detects a mid-sentence `/query` at `caretUTF16` (in `offsetSpace`, respecting
    /// `markedRangeUTF16`) and inserts `candidate` into the whole-message tray in one pure step.
    public static func insertFromMidSentence(
        _ candidate: SkillTrayCandidate,
        into parts: MessageParts,
        caretUTF16: Int,
        markedRangeUTF16: NSRange? = nil,
        offsetSpace: ComposerOffsetSpace = .bodyUTF16,
        isTurnRunning: Bool = false,
        activeBusyIntent: ComposerBusySendIntent? = nil
    ) -> Outcome {
        let detected = SkillSlashQuery.detect(
            in: parts,
            caretUTF16: caretUTF16,
            offsetSpace: offsetSpace,
            markedRangeUTF16: markedRangeUTF16
        )
        return insert(
            candidate,
            into: parts,
            acceptedQuery: detected,
            caretUTF16: caretUTF16,
            markedRangeUTF16: markedRangeUTF16,
            offsetSpace: offsetSpace,
            markedOffsetSpace: offsetSpace,
            isTurnRunning: isTurnRunning,
            activeBusyIntent: activeBusyIntent
        )
    }

    /// Removes `name` from the whole-message skill tray and re-evaluates follow-up routing.
    public static func remove(
        skill name: String,
        from parts: MessageParts,
        isTurnRunning: Bool = false,
        activeBusyIntent: ComposerBusySendIntent? = nil
    ) -> Removal {
        let canonical = MessageParts.canonicalSkillName(name)
        let hadSkill = parts.containsSkill(canonical)
        let updated = parts.removingSkill(canonical)
        let followUpAck = followUpAcknowledgment(
            skills: updated.skills,
            isTurnRunning: isTurnRunning,
            activeBusyIntent: activeBusyIntent
        )
        return Removal(
            removed: hadSkill,
            removedSkill: canonical,
            skills: updated.skills,
            updatedParts: updated,
            followUpAcknowledgment: followUpAck
        )
    }

    /// Returns the explicit follow-up mode acknowledgment whenever a turn is running and at least
    /// one whole-message skill is attached to the composer tray.
    public static func followUpAcknowledgment(
        skills: [String],
        isTurnRunning: Bool,
        activeBusyIntent: ComposerBusySendIntent?
    ) -> SkillFollowUpAcknowledgment? {
        guard isTurnRunning, !skills.isEmpty else { return nil }
        let notice = SkillTrayNotice(
            kind: .followUpSendNext,
            tone: .standard,
            symbol: "arrow.turn.up.right",
            message: String(localized: "Skills send as Send Next when this reply finishes.")
        )
        return SkillFollowUpAcknowledgment(
            routedIntent: .sendNext,
            requestedIntent: activeBusyIntent,
            notice: notice
        )
    }

    /// Revalidates `acceptedQuery` against `parts` and computes both body-space and editor-storage
    /// removal ranges without leaving double spaces, touching inline pills, or overlapping active
    /// IME marked text. Returns `nil` if the query is stale, invalid, or overlaps marked text.
    public static func removalRanges(
        for acceptedQuery: SkillSlashQuery,
        in parts: MessageParts,
        markedRangeUTF16: NSRange? = nil,
        markedOffsetSpace: ComposerOffsetSpace? = nil
    ) -> RemovalRanges? {
        guard parts.command == nil else { return nil }
        let map = ComposerOffsetMap(parts: parts)
        return removalRanges(
            for: acceptedQuery,
            in: parts,
            map: map,
            markedRangeUTF16: markedRangeUTF16,
            markedOffsetSpace: markedOffsetSpace ?? acceptedQuery.offsetSpace
        )
    }

    private static func removalRanges(
        for acceptedQuery: SkillSlashQuery,
        in parts: MessageParts,
        map: ComposerOffsetMap,
        markedRangeUTF16: NSRange?,
        markedOffsetSpace: ComposerOffsetSpace
    ) -> RemovalRanges? {
        let bodyQueryRange: NSRange
        switch acceptedQuery.offsetSpace {
        case .bodyUTF16:
            guard map.editorPlainTextRange(fromBody: acceptedQuery.rangeUTF16) != nil else { return nil }
            bodyQueryRange = acceptedQuery.rangeUTF16
        case .editorStorageUTF16:
            guard let mapped = map.bodyPlainTextRange(fromEditor: acceptedQuery.rangeUTF16) else { return nil }
            bodyQueryRange = mapped
        }

        let text = parts.body
        let utf16 = text.utf16
        guard bodyQueryRange.location >= 0,
              bodyQueryRange.length > 0,
              bodyQueryRange.location + bodyQueryRange.length <= utf16.count else {
            return nil
        }

        let startUTF16 = utf16.index(utf16.startIndex, offsetBy: bodyQueryRange.location)
        let endUTF16 = utf16.index(startUTF16, offsetBy: bodyQueryRange.length)
        guard let start = startUTF16.samePosition(in: text),
              let end = endUTF16.samePosition(in: text) else {
            return nil
        }

        // Revalidate that the draft still contains the exact accepted `/query` token with valid
        // slash boundaries before deleting anything.
        let slice = text[start..<end]
        guard slice == acceptedQuery.rawToken,
              slice.first == "/",
              slice.dropFirst().allSatisfy(SkillSlashQuery.isSkillNameCharacter),
              SkillSlashQuery.hasValidLeadingBoundary(
                  at: start,
                  offsetUTF16: bodyQueryRange.location,
                  in: text,
                  validReferences: map.validReferences
              ),
              SkillSlashQuery.hasValidTrailingBoundary(at: end, in: text) else {
            return nil
        }

        let bodyMarked = map.bodyOverlapRange(from: markedRangeUTF16, in: markedOffsetSpace)
        if let bodyMarked, rangesOverlap(bodyQueryRange, bodyMarked) {
            return nil
        }

        var candidate = bodyQueryRange
        let hasSpaceBefore = start > text.startIndex && text[text.index(before: start)] == " "
        let hasSpaceAfter = end < text.endIndex && text[end] == " "
        let hasClosingPunctuationAfter = end < text.endIndex && ",.;:!?)]}".contains(text[end])

        if hasSpaceAfter && (start == text.startIndex || hasSpaceBefore) {
            // Drop one trailing space at the start of text or between two spaces (`"Check /git now"` → `"Check now"`).
            let expanded = NSRange(location: candidate.location, length: candidate.length + 1)
            if map.editorPlainTextRange(fromBody: expanded) != nil,
               bodyMarked.map({ !rangesOverlap(expanded, $0) }) ?? true {
                candidate = expanded
            }
        } else if hasSpaceBefore && hasClosingPunctuationAfter {
            // Drop the leading space before punctuation (`"Check /git, please"` → `"Check, please"`).
            let expanded = NSRange(location: candidate.location - 1, length: candidate.length + 1)
            if map.editorPlainTextRange(fromBody: expanded) != nil,
               bodyMarked.map({ !rangesOverlap(expanded, $0) }) ?? true {
                candidate = expanded
            }
        }

        guard let editorRange = map.editorPlainTextRange(fromBody: candidate) else { return nil }
        return RemovalRanges(bodyUTF16: candidate, editorStorageUTF16: editorRange)
    }

    static func rangesOverlap(_ a: NSRange, _ b: NSRange) -> Bool {
        guard a.length > 0, b.length > 0 else { return false }
        let aEnd = a.location + a.length
        let bEnd = b.location + b.length
        return a.location < bEnd && b.location < aEnd
    }
}
