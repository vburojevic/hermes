import Foundation
import HermesPush

// Helpers: Hermes's delegated sub-agents (`delegate_task`), running in parallel and, with
// `delegation.max_spawn_depth` ≥ 2, delegating in turn (`docs/helpers.md`).
//
// Wire facts (tui_gateway, verified against the source):
// - `subagent.*` events arrive on the PARENT's runtime session, with no timestamps; the app stamps
//   arrival. Falsy keys are left out, not sent as null.
// - `task_index` is 0-based; `depth` is 0 for a helper Hermes started itself; `parent_id` names the
//   helper that started this one and is absent at depth 0.
// - Top-level delegations run in the background: helper events go on after the turn's
//   `message.complete`, and the results come back as a new turn.

/// `SubagentStatus` (`contracts/common.py`). `queued` and `running` are live; the rest are final.
public enum HelperStatus: String, Sendable, Hashable, CaseIterable {
    case queued, running, completed, failed, error, timeout, interrupted

    public init(wire: String?) {
        switch wire?.lowercased() {
        case "queued", "pending", "waiting": self = .queued
        case "running", "started", "active", nil, "": self = .running
        case "completed", "complete", "ok", "success", "done": self = .completed
        case "timeout", "timed_out", "stalled": self = .timeout
        case "interrupted", "cancelled", "canceled": self = .interrupted
        case "error": self = .error
        default: self = .failed
        }
    }

    public var isLive: Bool { self == .queued || self == .running }
    public var isFinished: Bool { !isLive }
    /// Failed, errored or timed out (interrupted is its own, quieter outcome).
    public var isFailure: Bool { self == .failed || self == .error || self == .timeout }
}

/// One of the last tool results (`output_tail`).
public struct HelperOutputLine: Hashable, Sendable {
    public var tool: String
    public var preview: String
    public var isError: Bool

    public init(tool: String, preview: String, isError: Bool = false) {
        self.tool = tool
        self.preview = preview
        self.isError = isError
    }
}

/// One helper, as the events, `subagent.list` and saved spawn trees describe it.
public struct Helper: Identifiable, Hashable, Sendable {
    /// `subagent_id` (`sa-<index>-<hex>`).
    public var id: String
    /// The helper that started this one; nil at depth 0.
    public var parentID: String?
    public var depth: Int
    public var goal: String
    /// 0-based, within its delegation.
    public var taskIndex: Int
    public var taskCount: Int
    public var model: String?
    public var delegationID: String?
    /// True when a reconnect supplied a delegation result but no subagent id.
    public var isSynthetic = false
    /// Stable across a real id and a reconnect's synthetic id. Nested helpers use their own id.
    public var failureKey: String {
        guard parentID == nil, depth == 0, let delegationID, !delegationID.isEmpty else { return id }
        return "delegation:\(Self.delegationBase(delegationID)):\(taskIndex)"
    }

    static func delegationBase(_ id: String) -> String {
        guard let dash = id.lastIndex(of: "-"), dash < id.index(before: id.endIndex),
              id[id.index(after: dash)...].allSatisfy(\.isNumber) else { return id }
        return String(id[..<dash])
    }

    /// The helper's own stored session.
    public var childSessionID: String?
    public var status: HelperStatus
    public var startedAt: Date?
    public var finishedAt: Date?
    public var durationSeconds: Double?
    public var toolCount: Int
    /// The tool it's in now, and what that call is about.
    public var currentTool: String?
    public var currentToolPreview: String?
    /// The last few tools it ran, newest last ("read_file  Hermes.xcodeproj/…").
    public var recentTools: [HelperOutputLine]
    public var thinking: String?
    public var summary: String?
    /// Why it failed ("Timed out after 600s"), from `text` on a failed `subagent.complete`.
    public var failureText: String?
    public var inputTokens: Int?
    public var outputTokens: Int?
    public var reasoningTokens: Int?
    public var apiCalls: Int?
    public var filesRead: [String]
    public var filesWritten: [String]
    public var outputTail: [HelperOutputLine]
    /// False once Hermes has drained the last steer (`subagent.list`).
    public var acceptingSteer: Bool
    /// It wrote files while running (a write tool ran), so Stop asks first.
    public var hasWritten: Bool
    /// Its result is unknown. The completed status is a compatibility placeholder, not a result.
    /// Keep the folded row rather than showing a result card until this becomes false.
    public var endedUnseen: Bool

    public init(
        id: String, parentID: String? = nil, depth: Int = 0, goal: String, taskIndex: Int = 0, taskCount: Int = 1,
        model: String? = nil, delegationID: String? = nil, status: HelperStatus = .running, startedAt: Date? = nil
    ) {
        self.id = id
        self.parentID = parentID
        self.depth = depth
        self.goal = goal
        self.taskIndex = taskIndex
        self.taskCount = taskCount
        self.model = model
        self.delegationID = delegationID
        self.status = status
        self.startedAt = startedAt
        toolCount = 0
        recentTools = []
        filesRead = []
        filesWritten = []
        outputTail = []
        acceptingSteer = true
        hasWritten = false
        endedUnseen = false
    }

    /// Hermes's words on why it failed, as its row shows them (`docs/errors.md` §8.5
    /// helper.failed): the first line, hidden characters shown, without a leading "Failed".
    public var failureFirstLine: String? {
        guard let first = failureText?.split(whereSeparator: \.isNewline).lazy
            .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty }) else { return nil }
        var line = Substring(first)
        if line.lowercased().hasPrefix("failed") {
            line = line.dropFirst("failed".count).drop { $0 == ":" || $0 == "·" || $0 == " " }
        }
        guard !line.isEmpty else { return nil }
        let shown: String = VisibleText.of(String(line))
        return shown
    }

    public var totalTokens: Int? {
        let parts = [inputTokens, outputTokens].compactMap { $0 }
        return parts.isEmpty ? nil : parts.reduce(0, +)
    }

    /// The note Hermes appends to the summary when a steer arrived after the helper's last step:
    /// "[steer did not land — the subagent finished before it could be delivered: <text>]".
    public var missedSteerText: String? {
        guard let summary, let range = summary.range(of: "[steer did not land") else { return nil }
        let tail = summary[range.upperBound...]
        guard let colon = tail.firstIndex(of: ":") else { return "" }
        var text = tail[tail.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("]") { text.removeLast() }
        return text
    }

    /// The summary without Hermes's missed-steer note.
    public var cleanSummary: String? {
        guard let summary else { return nil }
        if let range = summary.range(of: "[steer did not land") {
            let cleaned = summary[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : cleaned
        }
        return summary
    }

    static let writeTools: Set<String> = ["write_file", "patch", "edit_file", "apply_patch", "str_replace", "create_file", "file_write"]
}

/// What a failed helper's page got from its saved thread when it opened (`docs/helpers.md` §2, §4).
public enum HelperPageLoad: Sendable, Hashable {
    /// There is no child session id, so there is no thread to load: the page's own details
    /// (task, status, result) are its content.
    case noSession
    /// The saved thread loaded.
    case loaded
    /// The server answered that the child session does not exist: the page's own details count.
    case notFound
    /// The read failed (offline, timeout, any other error) or the connection is missing.
    case failed

    /// The outcome of a thread read that threw: a 404 saying the session does not exist (not a
    /// missing route, which is an older gateway) is `notFound`; anything else is `failed`.
    public init(_ error: any Error) {
        if case .http(404, let detail)? = error as? BackendClient.Failure,
           !(detail.map(HermesVersionGap.isMissingRoute) ?? false) {
            self = .notFound
        } else {
            self = .failed
        }
    }
}

extension Helper {
    /// A failed helper's mark clears once its page has loaded: its saved thread, or its own
    /// details when there is no thread to load (no child session, or the server says the session
    /// does not exist). A live helper, an unconfirmed result and a failed read never clear it.
    public func failureClears(on load: HelperPageLoad) -> Bool {
        guard status.isFailure, !endedUnseen else { return false }
        switch load {
        case .loaded, .notFound: return true
        case .noSession: return (childSessionID ?? "").isEmpty
        case .failed: return false
        }
    }
}

/// A delegation's helpers, with the ones they started under them.
public struct HelperTeam: Identifiable, Hashable, Sendable {
    /// The delegation id of its top-level call, or the first helper's id when Hermes didn't send one.
    public var id: String
    public var helpers: [String: Helper]
    /// Arrival order, for stable ordering of helpers with the same index.
    public var order: [String]
    /// The `delegate_task` call this team came from, when known.
    public var callID: String?
    /// The parent runtime session.
    public var sessionID: String?
    public var startedAt: Date?
    public var finishedAt: Date?
    /// Saved to the gateway's spawn-tree archive (`spawn_tree.save`).
    public var savedPath: String?
    /// Known only from `subagent.list`'s failed delegations: the saved tree has the rest.
    public var isPartial = false

    public init(id: String, callID: String? = nil, sessionID: String? = nil, startedAt: Date? = nil) {
        self.id = id
        helpers = [:]
        order = []
        self.callID = callID
        self.sessionID = sessionID
        self.startedAt = startedAt
    }

    // MARK: Shape

    /// Helpers Hermes started itself, in `task_index` order.
    public var topLevel: [Helper] {
        sorted(helpers.values.filter { $0.parentID == nil || helpers[$0.parentID!] == nil })
    }

    /// The helpers this one started, in `task_index` order.
    public func children(of id: String) -> [Helper] {
        sorted(helpers.values.filter { $0.parentID == id })
    }

    private func sorted(_ list: [Helper]) -> [Helper] {
        list.sorted { a, b in
            if a.taskIndex != b.taskIndex { return a.taskIndex < b.taskIndex }
            return (order.firstIndex(of: a.id) ?? 0) < (order.firstIndex(of: b.id) ?? 0)
        }
    }

    /// "1", or "1.2" for the second helper started by helper 1.
    public func number(of helper: Helper) -> String {
        var parts = ["\(helper.taskIndex + 1)"]
        var current = helper
        var guardDepth = 0
        while let parent = current.parentID.flatMap({ helpers[$0] }), guardDepth < 8 {
            parts.insert("\(parent.taskIndex + 1)", at: 0)
            current = parent
            guardDepth += 1
        }
        return parts.joined(separator: ".")
    }

    /// How many helpers the delegation asked for (its `task_count`), at least as many as seen.
    public var total: Int {
        max(topLevel.map(\.taskCount).max() ?? 0, topLevel.count)
    }

    /// Everyone on the team: the delegation's helpers and the ones they started ("Team · 5 helpers").
    public var everyone: Int {
        total + helpers.values.filter { $0.parentID.map { helpers[$0] != nil } ?? false }.count
    }

    public var all: [Helper] { Array(helpers.values) }
    public var failedCount: Int { helpers.values.filter(\.status.isFailure).count }
    public var isLive: Bool { helpers.values.contains { $0.status.isLive } }
    /// Every helper has finished (and at least one existed).
    public var isFinished: Bool { !helpers.isEmpty && !isLive }

    /// From the first start to the last finish.
    public var duration: TimeInterval? {
        let starts = helpers.values.compactMap(\.startedAt)
        guard let first = startedAt ?? starts.min() else { return nil }
        let ends = helpers.values.compactMap { helper -> Date? in
            if let finished = helper.finishedAt { return finished }
            if let start = helper.startedAt, let seconds = helper.durationSeconds { return start.addingTimeInterval(seconds) }
            return nil
        }
        guard let last = finishedAt ?? ends.max() else { return nil }
        return max(0, last.timeIntervalSince(first))
    }

    func contains(_ id: String) -> Bool { helpers[id] != nil }

    mutating func upsert(_ helper: Helper) {
        if helpers[helper.id] == nil { order.append(helper.id) }
        helpers[helper.id] = helper
    }
}

/// Whether a chat that has not finished a load still has work a reconnect must pick up again
/// (`botChatReconnected`). A new chat's first turn runs while `loadState` is still idle:
/// `session.create` attaches it to the roster and only the turn's end loads it. So an idle load
/// means "nothing happened here" only when no turn is working or finishing and no helper the
/// chat started is still live; otherwise the reconnect re-attaches so `session.resume` reads the
/// snapshot and `subagent.list` clears helpers the outage ended.
public enum ChatReattach {
    public static func isNeeded(working: Bool, finishing: Bool, hasLiveHelpers: Bool) -> Bool {
        working || finishing || hasLiveHelpers
    }
}

/// `delegation.status`: gateway-wide limits and the pause switch.
public struct DelegationStatus: Hashable, Sendable {
    /// New helpers can't start (`delegation.pause`); running ones finish. Process-wide, not saved.
    public var paused: Bool
    public var maxConcurrentChildren: Int
    public var maxSpawnDepth: Int
    /// Every live helper on the gateway, any session.
    public var activeCount: Int

    public init(paused: Bool = false, maxConcurrentChildren: Int = 10, maxSpawnDepth: Int = 1, activeCount: Int = 0) {
        self.paused = paused
        self.maxConcurrentChildren = maxConcurrentChildren
        self.maxSpawnDepth = maxSpawnDepth
        self.activeCount = activeCount
    }
}

/// `subagent.tail`: the end of a helper's live transcript.
public struct HelperTail: Hashable, Sendable {
    /// False once the helper has finished (the gateway only tails live helpers).
    public var available: Bool
    /// At most the last 16 KB; it can start mid-line.
    public var text: String
    public var truncated: Bool
}

/// `subagent.steer`.
public enum HelperSteerResult: String, Sendable {
    /// Accepted; the helper reads it after its current step (or misses it, see `missedSteerText`).
    case queued
    /// Not accepted: it finished, stopped taking notes, or belongs to another client.
    case rejected
}

/// A run saved to the gateway's spawn-tree archive (`spawn_tree.list`).
public struct SpawnTreeEntry: Identifiable, Hashable, Sendable {
    public var path: String
    public var sessionID: String
    public var label: String?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var count: Int

    public var id: String { path }
}

/// A cheap, equatable projection for the chat and call helper bar.
public struct HelperBarState: Equatable, Sendable {
    public struct Entry: Equatable, Sendable, Identifiable {
        public let teamID: String
        public let helper: Helper
        public var id: String { helper.id }
    }

    public let live: [Entry]
    public let failures: [Entry]
    public let tray: [Entry]
    public var faces: [Entry] { Array(live.prefix(5)) }
    public var isEmpty: Bool { tray.isEmpty }

    public init(teams: [HelperTeam], seenFailureKeys: Set<String>) {
        var entries: [Entry] = []
        for team in teams {
            for id in team.order {
                guard let helper = team.helpers[id] else { continue }
                // Nested failures remain individually visible; nested live work counts within its parent.
                let nested = helper.parentID != nil || helper.depth > 0
                if (!nested && helper.status.isLive) || (helper.status.isFailure && !helper.endedUnseen && !seenFailureKeys.contains(helper.failureKey)) {
                    entries.append(Entry(teamID: team.id, helper: helper))
                }
            }
        }
        // Stable tie ordering follows team and helper arrival order, including waiting helpers.
        tray = entries.enumerated().sorted { a, b in
            switch (a.element.helper.startedAt, b.element.helper.startedAt) {
            case let (x?, y?) where x != y: return x < y
            case (nil, _?): return false
            case (_?, nil): return true
            default: return a.offset < b.offset
            }
        }.map(\.element)
        live = tray.filter { $0.helper.status.isLive }
        failures = tray.filter { $0.helper.status.isFailure }
    }
}
