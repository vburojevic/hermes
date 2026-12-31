import Foundation

/// Pure rules for a helper's sub-thread, its cards and the follow-up in the main chat
/// (`docs/helpers.md` §2, §4).

/// The thread's own draft, per helper. It never reads or changes the main chat's draft.
public struct HelperDrafts: Equatable, Sendable {
    private var drafts: [String: String] = [:]

    public init() {}

    public func draft(for helperID: String) -> String { drafts[helperID] ?? "" }

    public mutating func setDraft(_ text: String, for helperID: String) {
        if text.isEmpty { drafts[helperID] = nil } else { drafts[helperID] = text }
    }

    /// The draft, cleared: the text moves along into the main chat's started message.
    public mutating func takeDraft(for helperID: String) -> String {
        defer { drafts[helperID] = nil }
        return drafts[helperID] ?? ""
    }
}

/// "Follow up in main chat": a started message that names the helper, merged after the main
/// chat's own draft without changing it. The same text merged twice is added once.
public enum HelperFollowUp {
    public static func name(of helper: Helper, number: String) -> String {
        let goal = helper.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        return goal.isEmpty ? String(localized: "Helper \(number)") : goal
    }

    public static func startedText(helperName: String, typed: String) -> String {
        let header = String(localized: "Follow up with helper: \(helperName)")
        let body = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return body.isEmpty ? header : "\(header)\n\(body)"
    }

    public static func merged(into draft: String, started: String) -> String {
        let block = started.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !block.isEmpty else { return draft }
        // The header is the started text's first line; the rest is what the person typed in the
        // thread. A second press for the same helper adds neither the header nor the same words
        // again; new text typed since still goes in, below what is there.
        let header = block.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            .first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        let body = block.dropFirst(header.count).trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = draft.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        if lines.contains(header) {
            guard !body.isEmpty, !alreadyIn(draft, body) else { return draft }
            return draft + "\n" + body
        }
        if draft.isEmpty { return block }
        if draft == block || draft.hasSuffix("\n" + block) { return draft }
        return draft + "\n" + block
    }

    /// True when the draft carries the text as a whole line or block of lines: a shorter piece of
    /// a line is new text and is kept (`docs/helpers.md` §4).
    static func alreadyIn(_ draft: String, _ text: String) -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return true }
        let wanted = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let have = draft.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard wanted.count <= have.count else { return false }
        return (0...(have.count - wanted.count)).contains { start in
            Array(have[start..<(start + wanted.count)]) == wanted
        }
    }
}

/// Whether the thread can take a note, or says why not, or offers the follow-up.
public enum HelperThreadBox: Equatable, Sendable {
    case compose
    case waitingForSlot
    case notTakingNotes
    case ended

    public init(helper: Helper) {
        if helper.status.isFinished {
            self = .ended
        } else if helper.status == .queued {
            self = .waitingForSlot
        } else if !helper.acceptingSteer {
            self = .notTakingNotes
        } else {
            self = .compose
        }
    }

    public var note: String? {
        switch self {
        case .compose, .ended: nil
        case .waitingForSlot: String(localized: "It starts when a slot is free. You can write to it then.")
        case .notTakingNotes: String(localized: "It isn't taking notes right now.")
        }
    }
}

/// One subagent's card in the chat: the same card while it runs and once it ends.
public struct HelperCardState: Identifiable, Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case queued, running, done, failed, stopped, ended
    }

    public let id: String
    public let name: String
    public let phase: Phase
    /// What it is doing, or what it ended as.
    public let activity: String

    public var isLive: Bool { phase == .queued || phase == .running }
    public var isFailure: Bool { phase == .failed }

    public init(helper: Helper, number: String) {
        id = helper.id
        name = HelperFollowUp.name(of: helper, number: number)
        if helper.endedUnseen {
            // The status is only a compatibility placeholder while the result is unknown.
            phase = .ended
        } else {
            switch helper.status {
            case .queued: phase = .queued
            case .running: phase = .running
            case .completed: phase = .done
            case .interrupted: phase = .stopped
            default: phase = .failed
            }
        }
        switch phase {
        case .queued:
            activity = String(localized: "Waiting for a free slot")
        case .running:
            if let tool = helper.currentTool, !tool.isEmpty {
                let preview = helper.currentToolPreview.flatMap { $0.isEmpty ? nil : $0 }
                activity = [tool, preview].compactMap { $0 }.joined(separator: " ")
            } else if let thinking = helper.thinking?.split(whereSeparator: \.isNewline).first.map(String.init),
                      !thinking.trimmingCharacters(in: .whitespaces).isEmpty {
                activity = thinking
            } else {
                activity = String(localized: "Running")
            }
        case .done:
            activity = String(localized: "Done")
        case .failed:
            activity = String(localized: "Failed")
        case .stopped:
            activity = String(localized: "Stopped")
        case .ended:
            activity = String(localized: "Ended")
        }
    }
}

public enum HelperCards {
    public static let firstPage = 5

    /// A finished team can show single cards, including helpers whose result is still unknown
    /// (shown as Ended until the real result arrives); a partial run or one missing helpers
    /// keeps today's row.
    public static func canShow(_ team: HelperTeam) -> Bool {
        team.isFinished && !team.isPartial && team.helpers.count >= team.everyone
    }

    /// One card per helper of the team, in `task_index` order: each top-level helper, then the
    /// helpers it started at any depth. Any helper left over (such as one in a parent cycle)
    /// follows in a stable order. Never the same helper twice.
    public static func states(for team: HelperTeam) -> [HelperCardState] {
        var ordered: [Helper] = []
        var seen: Set<String> = []
        func visit(_ helper: Helper) {
            guard seen.insert(helper.id).inserted else { return }
            ordered.append(helper)
            for child in team.children(of: helper.id) { visit(child) }
        }
        for helper in team.topLevel { visit(helper) }
        let rest = team.all.filter { !seen.contains($0.id) }.sorted { $0.id < $1.id }
        return (ordered + rest).map { HelperCardState(helper: $0, number: team.number(of: $0)) }
    }

    public static func shown(_ states: [HelperCardState], expanded: Bool) -> (shown: [HelperCardState], more: Int) {
        guard states.count > firstPage, !expanded else { return (states, 0) }
        return (Array(states.prefix(firstPage)), states.count - firstPage)
    }
}

/// Where a helper's thread shows (`docs/helpers.md` §2).
public enum HelperThreadSurface: Sendable, Hashable {
    /// iPhone pushed page over the chat.
    case pushedPage
    /// Sheet over a call.
    case callSheet
    /// The Inspector as a sheet (iPhone, iPad portrait).
    case inspectorSheet
    /// The Inspector beside the chat (Mac, iPad landscape).
    case sidePanel
}

/// What an approval that waits does to a helper's thread, and whether a tap may open one.
public struct HelperThreadVisibility: Equatable, Sendable {
    /// The thread closes so the approval card shows.
    public let closes: Bool
    /// A tap may open a helper's thread.
    public let opens: Bool

    public init(surface: HelperThreadSurface, approvalWaits: Bool) {
        switch surface {
        case .sidePanel:
            // Beside the chat the approval card stays visible, so the panel and a tap stay.
            closes = false
            opens = true
        case .pushedPage, .callSheet, .inspectorSheet:
            // Everywhere else the thread would cover the waiting approval.
            closes = approvalWaits
            opens = !approvalWaits
        }
    }
}

/// A note the person sent to a helper, as the thread draws it (`docs/helpers.md` §4).
public struct HelperThreadNote: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// Accepted; the helper reads it after its current step.
        case waiting
        /// Its next step came: the helper has it.
        case read
    }

    public let id: UUID
    public let text: String
    public let state: State
    public let sentAt: Date

    public init(id: UUID = UUID(), text: String, state: State, sentAt: Date) {
        self.id = id
        self.text = text
        self.state = state
        self.sentAt = sentAt
    }
}

/// How notes sit in a helper's saved thread (`docs/helpers.md` §4).
public enum HelperThreadOrder {
    /// How far a saved row's time may sit before the device's send time (clock difference).
    public static let clockAllowance: TimeInterval = 5

    /// The thread's items: the saved messages with each note the saved thread does not carry yet
    /// added as a steer row where it was sent, built once so a note never splits a turn.
    ///
    /// A saved steer row stands for one note, or for consecutive notes whose trimmed words joined
    /// with "\n" equal the row (Hermes joins the notes that wait before one step into one row).
    /// Each note matches once, its time is not before the send time (less the clock allowance).
    /// A saved row without a time never stands for a note, and never comes before the task when
    /// placing one.
    public static func items(_ messages: [SessionMessage], notes: [HelperThreadNote]) -> [TranscriptItem] {
        let local = unmatched(notes, in: messages)
        var placed: [(index: Int, order: Int, note: HelperThreadNote)] = local.enumerated().map { order, note in
            let index = messages.firstIndex { ($0.timestamp ?? .distantPast) > note.sentAt } ?? messages.count
            return (index, order, note)
        }
        placed.sort { a, b in
            a.index != b.index ? a.index < b.index : (a.note.sentAt != b.note.sentAt ? a.note.sentAt < b.note.sentAt : a.order < b.order)
        }
        var combined: [SessionMessage] = []
        var localNotes: [String: HelperThreadNote] = [:]
        var next = 0
        var syntheticID = 0
        for index in 0...messages.count {
            while next < placed.count, placed[next].index == index {
                let note = placed[next].note
                syntheticID -= 1
                var row = SessionMessage(id: syntheticID, role: "user", content: .text(note.text), timestamp: note.sentAt, displayKind: "steer")
                row.displayContent = note.text
                combined.append(row)
                localNotes["m\(syntheticID)"] = note
                next += 1
            }
            if index < messages.count { combined.append(messages[index]) }
        }
        return TranscriptBuilder.build(combined).map { item in
            switch item {
            case .user(var entry):
                if let note = localNotes[entry.id] {
                    entry.isSteer = true
                    entry.isWaiting = note.state == .waiting
                    entry.text = note.text
                }
                return .user(entry)
            case .assistant(var turn):
                for index in turn.steers.indices {
                    guard let note = localNotes[turn.steers[index].id] else { continue }
                    turn.steers[index].text = note.text
                    turn.steers[index].isWaiting = note.state == .waiting
                }
                return .assistant(turn)
            default:
                return item
            }
        }
    }

    /// The notes the saved thread does not carry yet, oldest first.
    static func unmatched(_ notes: [HelperThreadNote], in messages: [SessionMessage]) -> [HelperThreadNote] {
        var remaining = notes.sorted { $0.sentAt < $1.sentAt }
        for message in messages {
            guard message.role == "user", message.displayKind == "steer", let time = message.timestamp else { continue }
            let words = TranscriptBuilder.steerEntry(id: "", message: message).text
            let texts = remaining.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            var matched: ClosedRange<Int>?
            for start in remaining.indices where matched == nil {
                for end in start..<remaining.count {
                    guard texts[start...end].joined(separator: "\n") == words else { continue }
                    if remaining[start...end].allSatisfy({ time >= $0.sentAt.addingTimeInterval(-clockAllowance) }) {
                        matched = start...end
                    }
                    break
                }
            }
            if let matched { remaining.removeSubrange(matched) }
        }
        return remaining
    }
}
