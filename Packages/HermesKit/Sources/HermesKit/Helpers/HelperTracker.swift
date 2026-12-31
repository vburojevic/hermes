import Foundation

/// A chat's helper teams, built from `subagent.*` events, `subagent.list` snapshots and saved spawn
/// trees. One team per delegation (`delegate_task` call); helpers a helper started join its team
/// under it. Pure state, so the app can coalesce and the tests can drive it.
public struct HelperTracker: Hashable, Sendable {
    public private(set) var teams: [String: HelperTeam] = [:]
    /// Teams in the order they appeared.
    public private(set) var teamOrder: [String] = []
    /// `delegate_task` calls that started but haven't been matched to a team yet, oldest first.
    private var openCalls: [String] = []
    /// Which team each helper is in.
    private var helperTeam: [String: String] = [:]

    public init() {}

    public var orderedTeams: [HelperTeam] { teamOrder.compactMap { teams[$0] } }

    public func team(id: String) -> HelperTeam? { teams[id] }

    public func team(forCall callID: String) -> HelperTeam? {
        teams.values.first { $0.callID == callID }
    }

    public func team(containing helperID: String) -> HelperTeam? {
        helperTeam[helperID].flatMap { teams[$0] }
    }

    public func helper(_ id: String) -> Helper? {
        team(containing: id)?.helpers[id]
    }

    public var hasLiveHelpers: Bool { teams.values.contains(where: \.isLive) }

    // MARK: The parent turn's delegate_task call

    /// A `delegate_task` call started: the next team that appears belongs to it.
    public mutating func delegationStarted(callID: String) {
        guard !openCalls.contains(callID), team(forCall: callID) == nil else { return }
        openCalls.append(callID)
    }

    /// The call returned. In background mode its result names the delegation and its helpers:
    /// `{status: "dispatched", delegation_id, subagent_ids, goals, count, …}`.
    public mutating func delegationReturned(callID: String, result: JSONValue?, sessionID: String?, now: Date = .now) {
        let object = Self.object(result)
        guard let delegationID = object?["delegation_id"]?.stringValue, !delegationID.isEmpty else {
            // A result that names no delegation (an error, or a synchronous run): the call is
            // answered, and the next call's helpers are not its own.
            openCalls.removeAll { $0 == callID }
            return
        }
        var team = teams[delegationID] ?? HelperTeam(id: delegationID, callID: callID, sessionID: sessionID, startedAt: now)
        team.callID = callID
        if team.sessionID == nil { team.sessionID = sessionID }
        // Hermes stamps `delegation_id` on a child only after building it, so the queued
        // `subagent.spawn_requested` (and anything a helper's own helper sent) arrived without
        // one and sat in the call's placeholder team. The result names the real team: its
        // helpers move there with their progress, and the placeholder goes, so one helper is
        // never counted twice.
        // Only the helpers the result names (and theirs) move; another open call's helpers in the
        // same placeholder stay until their own result or a delegation_id brings them home.
        var named: Set<String> = []
        if case .array(let ids)? = object?["subagent_ids"] { named = Set(ids.compactMap(\.stringValue)) }
        let own = "call-\(callID)"
        for placeholderID in teams.keys.filter({ $0.hasPrefix("call-") && $0 != delegationID }) {
            guard var placeholder = teams[placeholderID] else { continue }
            var moving = named.isEmpty ? (placeholderID == own ? Set(placeholder.helpers.keys) : []) : named.intersection(placeholder.helpers.keys)
            var grew = true
            while grew {
                let kids = Set(placeholder.helpers.values.filter { $0.parentID.map(moving.contains) == true }.map(\.id)).subtracting(moving)
                grew = !kids.isEmpty
                moving.formUnion(kids)
            }
            for id in placeholder.order where moving.contains(id) {
                guard var helper = placeholder.helpers[id] else { continue }
                if team.helpers[id] == nil {
                    if helper.delegationID == nil { helper.delegationID = delegationID }
                    team.upsert(helper)
                }
                helperTeam[id] = delegationID
                if let started = helper.startedAt, team.startedAt == nil || started < team.startedAt! { team.startedAt = started }
                placeholder.helpers[id] = nil
            }
            placeholder.order.removeAll { moving.contains($0) }
            if placeholder.callID == callID { placeholder.callID = nil }
            if placeholder.helpers.isEmpty {
                teams[placeholderID] = nil
                teamOrder.removeAll { $0 == placeholderID }
            } else {
                teams[placeholderID] = placeholder
            }
        }
        // The call names every helper before all have started (workers can start before it
        // returns): the ones not seen yet are waiting to start.
        if case .array(let goals)? = object?["goals"], case .array(let ids)? = object?["subagent_ids"], goals.count == ids.count {
            for (index, pair) in zip(goals, ids).enumerated() {
                guard let id = pair.1.stringValue, let goal = pair.0.stringValue else { continue }
                adoptSynthetic(id: id, index: index, in: &team)
                if var helper = team.helpers[id] {
                    helper.goal = goal
                    helper.taskCount = goals.count
                    team.upsert(helper)
                    continue
                }
                team.upsert(Helper(id: id, goal: goal, taskIndex: index, taskCount: goals.count, delegationID: delegationID, status: .queued, startedAt: nil))
                helperTeam[id] = delegationID
            }
        }
        updateFinishTime(&team, now: now)
        insert(team)
        teams[delegationID] = team
        openCalls.removeAll { $0 == callID }
    }

    /// Reads a tool result that may be JSON text.
    public static func object(_ value: JSONValue?) -> JSONValue? {
        switch value {
        case .object?: value
        case .string(let text)?: JSONValue.parse(text).flatMap { if case .object = $0 { $0 } else { nil } }
        default: nil
        }
    }

    // MARK: Events

    /// Applies one `subagent.*` event; false when it changed nothing.
    @discardableResult
    public mutating func apply(type: String, payload: JSONValue, sessionID: String? = nil, now: Date = .now) -> Bool {
        guard type.hasPrefix("subagent."), let id = payload["subagent_id"]?.stringValue, !id.isEmpty else { return false }
        let teamID = teamID(for: id, payload: payload, sessionID: sessionID, now: now)
        guard var team = teams[teamID] else { return false }
        if payload["parent_id"]?.stringValue == nil, (Self.int(payload["depth"]) ?? 0) == 0,
           let index = Self.int(payload["task_index"]) ?? Self.index(fromID: id) {
            adoptSynthetic(id: id, index: index, in: &team)
        }
        var helper = team.helpers[id] ?? Helper(
            id: id,
            goal: payload["goal"]?.stringValue ?? "",
            taskIndex: Self.int(payload["task_index"]) ?? Self.index(fromID: id) ?? team.helpers.count,
            status: .queued
        )
        fill(&helper, from: payload)

        switch type {
        case "subagent.spawn_requested":
            if helper.status == .queued { helper.status = .queued }
        case "subagent.start":
            if helper.endedUnseen {
                helper.status = .running
                helper.endedUnseen = false
                helper.finishedAt = nil
            }
            if helper.status.isLive { helper.status = .running }
            if helper.startedAt == nil { helper.startedAt = now }
        case "subagent.thinking":
            if helper.status == .queued { helper.status = .running; helper.startedAt = helper.startedAt ?? now }
            if let text = payload["text"]?.stringValue, !text.isEmpty { helper.thinking = text }
        case "subagent.tool":
            if helper.status == .queued { helper.status = .running; helper.startedAt = helper.startedAt ?? now }
            let name = payload["tool_name"]?.stringValue ?? helper.currentTool ?? "tool"
            let preview = Self.preview(payload["tool_preview"]?.stringValue ?? payload["text"]?.stringValue ?? "", tool: name)
            helper.currentTool = name
            helper.currentToolPreview = preview
            helper.recentTools.append(HelperOutputLine(tool: name, preview: preview))
            if helper.recentTools.count > 3 { helper.recentTools.removeFirst(helper.recentTools.count - 3) }
            if Helper.writeTools.contains(name) { helper.hasWritten = true }
        case "subagent.progress":
            if helper.status == .queued { helper.status = .running; helper.startedAt = helper.startedAt ?? now }
        case "subagent.complete":
            let confirmed = helper.status.isFinished && !helper.endedUnseen
            helper.status = HelperStatus(wire: payload["status"]?.stringValue ?? "completed")
            if helper.status.isLive { helper.status = .completed }
            if !confirmed || helper.finishedAt == nil { helper.finishedAt = now }
            helper.durationSeconds = payload["duration_seconds"]?.doubleValue ?? helper.durationSeconds
            if helper.startedAt == nil, let seconds = helper.durationSeconds { helper.startedAt = now.addingTimeInterval(-seconds) }
            helper.summary = payload["summary"]?.stringValue ?? helper.summary
            if helper.status.isFailure || helper.status == .interrupted {
                helper.failureText = payload["text"]?.stringValue ?? helper.failureText
            } else if helper.summary == nil {
                helper.summary = payload["text"]?.stringValue
            }
            helper.inputTokens = Self.int(payload["input_tokens"]) ?? helper.inputTokens
            helper.outputTokens = Self.int(payload["output_tokens"]) ?? helper.outputTokens
            helper.reasoningTokens = Self.int(payload["reasoning_tokens"]) ?? helper.reasoningTokens
            helper.apiCalls = Self.int(payload["api_calls"]) ?? helper.apiCalls
            if let read = Self.strings(payload["files_read"]) { helper.filesRead = read }
            if let written = Self.strings(payload["files_written"]) { helper.filesWritten = written }
            if case .array(let tail)? = payload["output_tail"] {
                helper.outputTail = tail.compactMap { row in
                    guard let tool = row["tool"]?.stringValue else { return nil }
                    return HelperOutputLine(tool: tool, preview: Self.preview(row["preview"]?.stringValue ?? "", tool: tool), isError: row["is_error"]?.boolValue ?? false)
                }
            }
            helper.currentTool = nil
            helper.currentToolPreview = nil
            helper.acceptingSteer = false
            helper.endedUnseen = false
        default:
            return false
        }
        team.upsert(helper)
        updateFinishTime(&team, now: now)
        teams[teamID] = team
        return true
    }

    private mutating func fill(_ helper: inout Helper, from payload: JSONValue) {
        if let goal = payload["goal"]?.stringValue, !goal.isEmpty { helper.goal = goal }
        if let index = Self.int(payload["task_index"]) { helper.taskIndex = index }
        if let count = Self.int(payload["task_count"]) { helper.taskCount = count }
        if let depth = Self.int(payload["depth"]) { helper.depth = depth }
        if let parent = payload["parent_id"]?.stringValue, !parent.isEmpty { helper.parentID = parent }
        if let model = payload["model"]?.stringValue, !model.isEmpty { helper.model = model }
        if let delegation = payload["delegation_id"]?.stringValue, !delegation.isEmpty { helper.delegationID = delegation }
        if let child = payload["child_session_id"]?.stringValue, !child.isEmpty { helper.childSessionID = child }
        if let count = Self.int(payload["tool_count"]) { helper.toolCount = max(helper.toolCount, count) }
    }

    /// The team an event's helper belongs to, creating it on first sight.
    private mutating func teamID(for helperID: String, payload: JSONValue, sessionID: String?, now: Date) -> String {
        if let existing = helperTeam[helperID], teams[existing] != nil {
            // A top-level helper that sat in a call's placeholder goes home once an event names its delegation.
            if existing.hasPrefix("call-"), let delegation = payload["delegation_id"]?.stringValue, !delegation.isEmpty,
               var from = teams[existing], let helper = from.helpers[helperID], helper.parentID == nil,
               payload["parent_id"]?.stringValue == nil {
                let base = Helper.delegationBase(delegation)
                let home = teams[base] != nil ? base : delegation
                if teams[home] == nil { insert(HelperTeam(id: home, callID: nil, sessionID: sessionID, startedAt: helper.startedAt ?? now)) }
                from.helpers[helperID] = nil
                from.order.removeAll { $0 == helperID }
                if from.helpers.isEmpty { teams[existing] = nil; teamOrder.removeAll { $0 == existing } } else { teams[existing] = from }
                var moved = helper
                if moved.delegationID == nil { moved.delegationID = delegation }
                teams[home]?.upsert(moved)
                helperTeam[helperID] = home
                return home
            }
            return existing
        }
        // A helper started by a helper joins its team.
        if let parent = payload["parent_id"]?.stringValue, let parentTeam = helperTeam[parent], teams[parentTeam] != nil {
            helperTeam[helperID] = parentTeam
            return parentTeam
        }
        let delegation = payload["delegation_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let base = delegation.map(Helper.delegationBase)
        // The oldest `delegate_task` call still waiting for its team gets this one, and its later
        // helpers join the placeholder it opened (`call-<callID>`) until the result names the real
        // team (`delegationReturned` moves them there).
        let call = openCalls.first
        let placeholder = call.map { c in teams.values.first { $0.callID == c }?.id ?? "call-\(c)" }
        let id = base.flatMap { teams[$0] == nil ? nil : $0 } ?? delegation ?? placeholder ?? "team-\(helperID)"
        if teams[id] == nil {
            insert(HelperTeam(id: id, callID: id == placeholder ? call : nil, sessionID: sessionID, startedAt: now))
        }
        helperTeam[helperID] = id
        return id
    }

    private mutating func adoptSynthetic(id: String, index: Int, in team: inout HelperTeam) {
        guard team.helpers[id] == nil,
              let old = team.helpers.values.first(where: { $0.isSynthetic && $0.parentID == nil && $0.taskIndex == index }) else { return }
        var helper = old
        helper.id = id
        helper.isSynthetic = false
        team.helpers[old.id] = nil
        team.helpers[id] = helper
        if let position = team.order.firstIndex(of: old.id) { team.order[position] = id }
        helperTeam[old.id] = nil
        helperTeam[id] = team.id
    }

    private mutating func insert(_ team: HelperTeam) {
        if teams[team.id] == nil { teamOrder.append(team.id) }
        teams[team.id] = team
    }

    private func updateFinishTime(_ team: inout HelperTeam, now: Date) {
        team.finishedAt = team.isFinished
            ? (team.helpers.values.compactMap(\.finishedAt).max() ?? team.finishedAt ?? now)
            : nil
    }

    // MARK: Snapshots

    /// Reconciles with `subagent.list` (on open and on resume): live helpers it lists are running;
    /// helpers this chat thought live that it doesn't list finished while nobody watched; failed
    /// background delegations it reports are marked failed.
    public mutating func reconcile(list result: JSONValue, sessionID: String?, now: Date = .now) {
        var live: Set<String> = []
        if case .array(let rows)? = result["subagents"] {
            for row in rows {
                guard let id = row["subagent_id"]?.stringValue, !id.isEmpty else { continue }
                live.insert(id)
                let teamID = teamID(for: id, payload: row, sessionID: sessionID, now: now)
                guard var team = teams[teamID] else { continue }
                if row["parent_id"]?.stringValue == nil, (Self.int(row["depth"]) ?? 0) == 0,
                   let index = Self.int(row["task_index"]) ?? Self.index(fromID: id) {
                    adoptSynthetic(id: id, index: index, in: &team)
                }
                var helper = team.helpers[id] ?? Helper(id: id, goal: row["goal"]?.stringValue ?? "", taskIndex: Self.index(fromID: id) ?? 0, status: .running)
                fill(&helper, from: row)
                if helper.taskIndex == 0, let index = Self.index(fromID: id) { helper.taskIndex = index }
                let status = HelperStatus(wire: row["status"]?.stringValue)
                if helper.endedUnseen && status.isLive {
                    helper.status = status
                    helper.endedUnseen = false
                    helper.finishedAt = nil
                } else if helper.status.isLive {
                    helper.status = status
                }
                if let started = row["started_at"]?.doubleValue { helper.startedAt = Date(timeIntervalSince1970: started) }
                if let last = row["last_tool"]?.stringValue, !last.isEmpty { helper.currentTool = last }
                if helper.status.isLive, let accepting = row["accepting_steer"]?.boolValue { helper.acceptingSteer = accepting }
                team.upsert(helper)
                updateFinishTime(&team, now: now)
                teams[teamID] = team
            }
        }
        for teamID in teamOrder {
            guard var team = teams[teamID], sessionID == nil || team.sessionID == nil || team.sessionID == sessionID else { continue }
            var changed = false
            // Hermes lists a helper once it runs; one waiting for a slot waits on a running
            // sibling, so with none of its team listed it isn't waiting any more either.
            let anyListed = team.helpers.keys.contains(where: live.contains)
            for (id, var helper) in team.helpers where !live.contains(id) && (helper.status == .running || (helper.status == .queued && !anyListed)) {
                helper.status = .completed
                helper.endedUnseen = true
                helper.finishedAt = helper.finishedAt ?? now
                helper.currentTool = nil
                helper.acceptingSteer = false
                team.helpers[id] = helper
                changed = true
            }
            if changed {
                updateFinishTime(&team, now: now)
                teams[teamID] = team
            }
        }
        if case .array(let failures)? = result["delegations"] {
            for row in failures {
                guard let delegation = row["delegation_id"]?.stringValue, let index = Self.int(row["task_index"]) else { continue }
                let base = Helper.delegationBase(delegation)
                if teams[base] == nil {
                    var partial = HelperTeam(id: base, sessionID: sessionID, startedAt: row["dispatched_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:)))
                    partial.isPartial = true
                    insert(partial)
                }
                guard var team = teams[base] else { continue }
                var helper = team.helpers.values.first { $0.parentID == nil && $0.taskIndex == index }
                    ?? Helper(id: "\(base)-\(index)", goal: row["goal"]?.stringValue ?? "", taskIndex: index, delegationID: base, status: .queued)
                if team.helpers[helper.id] == nil { helper.isSynthetic = true }
                guard helper.status.isLive || helper.endedUnseen else { continue }
                let status = Self.outcomeStatus(row["status"]?.stringValue ?? "failed")
                helper.status = status == .completed ? .failed : (status ?? .completed)
                helper.failureText = row["error"]?.stringValue ?? helper.failureText
                helper.endedUnseen = status == nil
                if let done = row["completed_at"]?.doubleValue { helper.finishedAt = Date(timeIntervalSince1970: done) }
                team.upsert(helper)
                helperTeam[helper.id] = base
                updateFinishTime(&team, now: now)
                teams[base] = team
            }
        }
        // Outcomes identify a child by delegation and task index, not helper id.
        if case .array(let outcomes)? = result["outcomes"] {
            for row in outcomes {
                guard let delegation = row["delegation_id"]?.stringValue,
                      let index = Self.int(row["task_index"]),
                      let wire = row["status"]?.stringValue else { continue }
                let base = Helper.delegationBase(delegation)
                let known = teams.values.contains { team in
                    (sessionID == nil || team.sessionID == nil || team.sessionID == sessionID) &&
                    team.helpers.values.contains { Helper.delegationBase($0.delegationID ?? team.id) == base && $0.taskIndex == index }
                }
                if !known {
                    if teams[base] == nil {
                        var partial = HelperTeam(id: base, sessionID: sessionID)
                        partial.isPartial = true
                        insert(partial)
                    }
                    if var team = teams[base], sessionID == nil || team.sessionID == nil || team.sessionID == sessionID {
                        var helper = Helper(id: "\(base)-\(index)", goal: "", taskIndex: index, delegationID: base, status: .queued)
                        helper.isSynthetic = true
                        team.upsert(helper)
                        helperTeam[helper.id] = base
                        teams[base] = team
                    }
                }
                guard let teamID = teamOrder.first(where: { id in
                          guard let team = teams[id], sessionID == nil || team.sessionID == nil || team.sessionID == sessionID else { return false }
                          return team.helpers.values.contains { Helper.delegationBase($0.delegationID ?? team.id) == Helper.delegationBase(delegation) && $0.taskIndex == index }
                      }),
                      var team = teams[teamID],
                      var helper = team.helpers.values.first(where: { Helper.delegationBase($0.delegationID ?? team.id) == Helper.delegationBase(delegation) && $0.taskIndex == index }) else { continue }
                let status = Self.outcomeStatus(wire)
                guard (status?.isFinished ?? true), helper.status.isLive || helper.endedUnseen else { continue }
                helper.status = status ?? .completed
                helper.endedUnseen = status == nil
                helper.finishedAt = row["completed_at"]?.doubleValue.map(Date.init(timeIntervalSince1970:)) ?? helper.finishedAt ?? now
                helper.currentTool = nil
                helper.acceptingSteer = false
                team.upsert(helper)
                updateFinishTime(&team, now: now)
                teams[teamID] = team
            }
        }
    }

    /// A team from a saved spawn tree (`spawn_tree.load`), for a run that is no longer live.
    /// It replaces a team known only in part (from `subagent.list`'s failures); a live one stays.
    public mutating func load(tree: HelperTeam) {
        if let existing = teams[tree.id] {
            guard existing.isPartial else { return }
            var merged = tree
            merged.callID = existing.callID ?? tree.callID
            merged.sessionID = existing.sessionID ?? tree.sessionID
            for id in existing.helpers.keys where tree.helpers[id] == nil { helperTeam[id] = nil }
            teams[tree.id] = merged
        } else {
            insert(tree)
        }
        for id in tree.helpers.keys { helperTeam[id] = tree.id }
    }

    public mutating func markSaved(teamID: String, path: String) {
        teams[teamID]?.savedPath = path
    }

    /// After `subagent.steer` answered: a rejected helper won't read anything more.
    public mutating func steerRejected(helperID: String) {
        guard let teamID = helperTeam[helperID] else { return }
        teams[teamID]?.helpers[helperID]?.acceptingSteer = false
    }

    // MARK: Helpers

    private static func outcomeStatus(_ wire: String) -> HelperStatus? {
        switch wire.lowercased() {
        case "queued", "pending", "waiting", "running", "started", "active",
             "completed", "complete", "ok", "success", "done", "failed", "error",
             "timeout", "timed_out", "stalled", "interrupted", "cancelled", "canceled":
            return HelperStatus(wire: wire)
        default:
            return nil
        }
    }

    static func int(_ value: JSONValue?) -> Int? {
        value?.truncatedIntValue
    }

    /// A helper's step as Hermes previews it, except typing and Passwords, whose previews can hold
    /// what was typed (`docs/web.md` §4.1, `WebStep.hidesArguments`).
    static func preview(_ preview: String, tool: String) -> String {
        WebStep.hidesArguments(tool) ? "" : preview
    }

    static func strings(_ value: JSONValue?) -> [String]? {
        guard case .array(let rows)? = value else { return nil }
        return rows.compactMap(\.stringValue)
    }

    /// `sa-<task_index>-<hex>` → the index (`subagent.list` rows don't carry it).
    static func index(fromID id: String) -> Int? {
        let parts = id.split(separator: "-")
        guard parts.count >= 3, parts[0] == "sa" else { return nil }
        return Int(parts[1])
    }
}
