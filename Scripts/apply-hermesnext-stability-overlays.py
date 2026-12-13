#!/usr/bin/env python3
"""Apply HermesNext stability overlays (HelperTracker team dedup + resting/localItems + Inspector team tab + helper completeness fixes) to a disposable build checkout."""
import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]


def warning(message):
    print("::warning::HermesNext stability overlay: " + message)


def apply_helper_team_dedup(root):
    """Prevent duplicate 'Waiting for free slot' helper team cards when spawn_requested arrives without delegation_id."""
    target = root / "Packages/HermesKit/Sources/HermesKit/Helpers/HelperTracker.swift"
    if not target.is_file():
        warning("helper team dedup: HelperTracker.swift missing; keeping upstream")
        return False

    patches = [
        (
            """    public mutating func delegationReturned(callID: String, result: JSONValue?, sessionID: String?, now: Date = .now) {
        let object = Self.object(result)
        guard let delegationID = object?["delegation_id"]?.stringValue, !delegationID.isEmpty else { return }
        var team = teams[delegationID] ?? HelperTeam(id: delegationID, callID: callID, sessionID: sessionID, startedAt: now)
        team.callID = callID
        if team.sessionID == nil { team.sessionID = sessionID }
        // The call names every helper before all have started (workers can start before it
        // returns): the ones not seen yet are waiting to start.
        if case .array(let goals)? = object?["goals"], case .array(let ids)? = object?["subagent_ids"], goals.count == ids.count {
            for (index, pair) in zip(goals, ids).enumerated() {
                guard let id = pair.1.stringValue, let goal = pair.0.stringValue, team.helpers[id] == nil else { continue }
                team.upsert(Helper(id: id, goal: goal, taskIndex: index, taskCount: goals.count, delegationID: delegationID, status: .queued, startedAt: nil))
                helperTeam[id] = delegationID
            }
        }
        team.finishedAt = team.isFinished ? team.finishedAt : nil
        insert(team)
        teams[delegationID] = team
        openCalls.removeAll { $0 == callID }
    }""",
            """    public mutating func delegationReturned(callID: String, result: JSONValue?, sessionID: String?, now: Date = .now) {
        let object = Self.object(result)
        guard let delegationID = object?["delegation_id"]?.stringValue, !delegationID.isEmpty else {
            openCalls.removeAll { $0 == callID }
            return
        }
        var team = teams[delegationID] ?? HelperTeam(id: delegationID, callID: callID, sessionID: sessionID, startedAt: now)
        team.callID = callID
        if team.sessionID == nil { team.sessionID = sessionID }

        // HermesNext: adopt any provisional team created for this call (`call-<callID>`) before
        // `delegation_id` arrived, preserving live helper states and pruning the empty shell.
        let callTeamIDs = teamOrder.filter { id in
            id != delegationID && (id == "call-\\(callID)" || teams[id]?.callID == callID)
        }
        for oldTeamID in callTeamIDs {
            guard let oldTeam = teams[oldTeamID] else { continue }
            if let oldStart = oldTeam.startedAt {
                if let current = team.startedAt {
                    if oldStart < current { team.startedAt = oldStart }
                } else {
                    team.startedAt = oldStart
                }
            }
            if team.sessionID == nil { team.sessionID = oldTeam.sessionID }
            for helperID in oldTeam.order {
                guard var moved = oldTeam.helpers[helperID] else { continue }
                moved.delegationID = delegationID
                if team.helpers[helperID] == nil {
                    team.upsert(moved)
                }
                helperTeam[helperID] = delegationID
            }
            teams.removeValue(forKey: oldTeamID)
            teamOrder.removeAll { $0 == oldTeamID }
        }

        // The call names every helper before all have started (workers can start before it
        // returns): the ones not seen yet are waiting to start. Also migrate any helper that
        // landed in an orphan `team-<id>` provisional team before `delegationReturned` arrived.
        if case .array(let goals)? = object?["goals"], case .array(let ids)? = object?["subagent_ids"], goals.count == ids.count {
            for (index, pair) in zip(goals, ids).enumerated() {
                guard let id = pair.1.stringValue, let goal = pair.0.stringValue else { continue }
                if let oldTeamID = helperTeam[id], oldTeamID != delegationID, var oldTeam = teams[oldTeamID] {
                    if var moved = oldTeam.helpers.removeValue(forKey: id) {
                        oldTeam.order.removeAll { $0 == id }
                        if moved.goal.isEmpty { moved.goal = goal }
                        moved.taskIndex = index
                        moved.taskCount = goals.count
                        moved.delegationID = delegationID
                        if team.helpers[id] == nil {
                            team.upsert(moved)
                        }
                    }
                    if oldTeam.helpers.isEmpty {
                        teams.removeValue(forKey: oldTeamID)
                        teamOrder.removeAll { $0 == oldTeamID }
                    } else {
                        teams[oldTeamID] = oldTeam
                    }
                }
                if var existing = team.helpers[id] {
                    if existing.goal.isEmpty { existing.goal = goal }
                    existing.taskIndex = index
                    existing.taskCount = goals.count
                    existing.delegationID = delegationID
                    team.upsert(existing)
                } else {
                    team.upsert(Helper(id: id, goal: goal, taskIndex: index, taskCount: goals.count, delegationID: delegationID, status: .queued, startedAt: nil))
                }
                helperTeam[id] = delegationID
            }
        }
        team.finishedAt = team.isFinished ? team.finishedAt : nil
        insert(team)
        teams[delegationID] = team
        openCalls.removeAll { $0 == callID }
    }""",
        ),
        (
            """        let delegation = payload["delegation_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let id = delegation ?? openCalls.first.map { "call-\\($0)" } ?? "team-\\(helperID)"
        if teams[id] == nil {
            // The oldest `delegate_task` call still waiting for its team gets this one.
            let call = openCalls.first
            if call != nil { openCalls.removeFirst() }
            insert(HelperTeam(id: id, callID: call, sessionID: sessionID, startedAt: now))
        }
        helperTeam[helperID] = id
        return id""",
            """        let delegation = payload["delegation_id"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let id = delegation ?? openCalls.first.map { "call-\\($0)" } ?? "team-\\(helperID)"
        if teams[id] == nil {
            // The oldest `delegate_task` call still waiting for its team gets this one.
            // HermesNext: when `delegation_id` is absent (e.g. `subagent.spawn_requested` before
            // `delegationReturned`), keep `call` in `openCalls` so sibling helpers from the same
            // `delegate_task` call share `call-<callID>` instead of spawning orphan `team-<id>` cards.
            let call = openCalls.first
            if delegation != nil, call != nil { openCalls.removeFirst() }
            insert(HelperTeam(id: id, callID: call, sessionID: sessionID, startedAt: now))
        }
        helperTeam[helperID] = id
        return id""",
        ),
    ]

    text = target.read_text()
    if any(text.count(exp) != 1 for exp, _ in patches):
        warning("helper team dedup: anchor changed; keeping upstream")
        return False
    for exp, rep in patches:
        text = text.replace(exp, rep, 1)
    target.write_text(text)
    return True


def apply_resting_and_local_items_fix(root):
    """Make resting notice state-driven (auto-clears on wake/send) and stop orphaned localItems from dropping below newer replies."""
    model_target = root / "App/Model/ConversationModel.swift"
    view_target = root / "App/Views/Chat/TranscriptView.swift"
    if not model_target.is_file() or not view_target.is_file():
        warning("resting & local items fix: source missing; keeping upstream")
        return False

    model_patches = [
        (
            "    @ObservationIgnored private var localItems: [(after: String?, item: TranscriptItem)] = []",
            "    @ObservationIgnored private var localItems: [(after: String?, item: TranscriptItem)] = []\n"
            "    @ObservationIgnored private var localItemDates: [String: Date] = [:]",
        ),
        (
            """    private func mergeLocalItems(into built: [TranscriptItem]) -> [TranscriptItem] {
        guard !localItems.isEmpty else { return built }
        var merged = built
        let ids = Set(built.map(\\.id))
        var questions: [(after: String?, notice: Notice)] = []
        for (anchor, item) in localItems where !ids.contains(item.id) {
            if case .notice(let notice) = item, notice.question != nil {
                questions.append((anchor, notice))
                continue
            }
            if let index = anchor.flatMap({ id in merged.firstIndex { $0.id == id } }) {
                var insertAt = index + 1
                // Keep several local items after the same anchor in the order they were made.
                while insertAt < merged.count, localItems.contains(where: { $0.item.id == merged[insertAt].id }) { insertAt += 1 }
                merged.insert(item, at: insertAt)
            } else {
                merged.append(item)
            }
        }
        return QuestionPlacement.place(questions, in: merged)
    }

    private func appendLocal(_ item: TranscriptItem) {
        localItems.append((items.last?.id, item))
        if case .notice(let notice) = item, notice.question != nil {
            items = QuestionPlacement.place([(items.last?.id, notice)], in: items)
        } else {
            items.append(item)
        }
    }

    private func updateCommand(_ id: String, _ change: (inout CommandEntry) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }), case .command(var entry) = items[index] {
            change(&entry)
            items[index] = .command(entry)
            if let local = localItems.firstIndex(where: { $0.item.id == id }) {
                localItems[local].item = .command(entry)
            }
        }
    }

    /// Try Again on a command that didn't run (`docs/errors.md` §8.6): its card goes and the
    /// command runs again.
    func retryCommand(_ entry: CommandEntry) {
        removeLocal(entry.id)
        runCommand(entry.name, argument: entry.argument)
    }

    private func removeLocal(_ id: String) {
        items.removeAll { $0.id == id }
        localItems.removeAll { $0.item.id == id }
    }""",
            """    private static func itemTimestamp(_ row: TranscriptItem) -> Date? {
        switch row {
        case .user(let entry): entry.timestamp
        case .assistant(let turn): turn.startedAt
        case .command(let command): command.timestamp
        case .notice(let notice): notice.timestamp
        }
    }

    private func mergeLocalItems(into built: [TranscriptItem]) -> [TranscriptItem] {
        guard !localItems.isEmpty else { return built }
        var merged = built
        let ids = Set(built.map(\\.id))
        let localIDSet = Set(localItems.map(\\.item.id))
        let earliestBuiltDate = built.compactMap(Self.itemTimestamp).first
        let latestBuiltDate = built.compactMap(Self.itemTimestamp).last
        var questions: [(after: String?, notice: Notice)] = []
        for (anchor, item) in localItems where !ids.contains(item.id) {
            if case .notice(let notice) = item, notice.question != nil {
                questions.append((anchor, notice))
                continue
            }
            let resolvedIndex: Int? = anchor.flatMap { anchorID in
                merged.firstIndex { row in
                    row.id == anchorID || rowAliases[row.id] == anchorID
                }
            }
            if let index = resolvedIndex {
                var insertAt = index + 1
                // Keep several local items after the same anchor in the order they were made.
                while insertAt < merged.count, localIDSet.contains(merged[insertAt].id) { insertAt += 1 }
                merged.insert(item, at: insertAt)
                continue
            }
            if merged.isEmpty {
                merged.append(item)
                continue
            }
            let createdAt = localItemDates[item.id] ?? Self.itemTimestamp(item)
            // Older than the current loaded page: keep hidden until earlier pages load.
            if let createdAt, let earliestBuiltDate, createdAt < earliestBuiltDate {
                continue
            }
            // Orphaned failed commands should never drop below newer replies.
            if case .command(let command) = item, case .failed = command.outcome,
               let createdAt, let latestBuiltDate, createdAt <= latestBuiltDate {
                continue
            }
            // Within the current window's time span: place chronologically instead of appending to the end.
            if let createdAt, let latestBuiltDate, createdAt <= latestBuiltDate {
                if let timeAnchor = merged.lastIndex(where: { row in
                    !localIDSet.contains(row.id) && (Self.itemTimestamp(row).map { $0 <= createdAt } ?? false)
                }) {
                    var insertAt = timeAnchor + 1
                    while insertAt < merged.count, localIDSet.contains(merged[insertAt].id) { insertAt += 1 }
                    merged.insert(item, at: insertAt)
                }
                continue
            }
            // Only append to the end when explicitly unanchored or strictly newer than the latest stored item.
            if anchor == nil {
                merged.append(item)
            } else if let createdAt, let latestBuiltDate, createdAt > latestBuiltDate {
                merged.append(item)
            }
        }
        return QuestionPlacement.place(questions, in: merged)
    }

    private func appendLocal(_ item: TranscriptItem) {
        let localIDSet = Set(localItems.map(\\.item.id))
        let serverAnchor = items.last(where: { !localIDSet.contains($0.id) })?.id
        localItemDates[item.id] = .now
        localItems.append((serverAnchor, item))
        if case .notice(let notice) = item, notice.question != nil {
            items = QuestionPlacement.place([(serverAnchor, notice)], in: items)
        } else {
            items.append(item)
        }
    }

    private func updateCommand(_ id: String, _ change: (inout CommandEntry) -> Void) {
        if let index = items.firstIndex(where: { $0.id == id }), case .command(var entry) = items[index] {
            change(&entry)
            items[index] = .command(entry)
            if let local = localItems.firstIndex(where: { $0.item.id == id }) {
                localItems[local].item = .command(entry)
            }
        }
    }

    /// Try Again on a command that didn't run (`docs/errors.md` §8.6): its card goes and the
    /// command runs again.
    func retryCommand(_ entry: CommandEntry) {
        removeLocal(entry.id)
        runCommand(entry.name, argument: entry.argument)
    }

    private func removeLocal(_ id: String) {
        items.removeAll { $0.id == id }
        localItems.removeAll { $0.item.id == id }
        localItemDates.removeValue(forKey: id)
    }""",
        ),
        (
            "        start(text: parts.body, images: images, files: documents, skills: parts.skills, parts: parts)\n"
            "        sentPast(passing)",
            "        if isResting { isResting = false }\n"
            "        start(text: parts.body, images: images, files: documents, skills: parts.skills, parts: parts)\n"
            "        sentPast(passing)",
        ),
        (
            "            runtimeSessionID = runtime\n"
            "            if !isBotChat { roster.attach(self) }",
            "            runtimeSessionID = runtime\n"
            "            if isResting { isResting = false }\n"
            "            if !isBotChat { roster.attach(self) }",
        ),
        (
            """        if event.type == "session.reclaimed" {
            // The gateway put this idle chat to sleep; the next message resumes it.
            isResting = true
            runtimeSessionID = nil
            replayCursor = ReplayCursor()
            nextTurn = NextTurnHold()
            appliedRunSettings = nil
            if !items.isEmpty {
                addReceipt(String(localized: "This chat was resting · it picks up where you left off"), symbol: "moon.zzz")
            }
            return
        }""",
            """        if event.type == "session.reclaimed" {
            // The gateway put this idle chat to sleep; the next message resumes it.
            // HermesNext: drive the resting notice purely from `isResting` state in TranscriptView
            // so it never duplicates or drops below newer replies in `localItems`.
            isResting = true
            runtimeSessionID = nil
            replayCursor = ReplayCursor()
            nextTurn = NextTurnHold()
            appliedRunSettings = nil
            return
        }""",
        ),
        (
            "        connectionNote = nil\n"
            '        if Self.turnEvents.contains(event.type) || event.type == "message.complete" {',
            "        connectionNote = nil\n"
            "        if isResting { isResting = false }\n"
            '        if Self.turnEvents.contains(event.type) || event.type == "message.complete" {',
        ),
    ]

    view_expected = (
        "                    // While a turn runs the card is about an earlier one, and its Try Again can't act yet.\n"
        "                    // A turn the app lost track of says so in its own header, with Reload.\n"
        "                    if let failure = conversation.turnError, !conversation.isWorking, LostTurn(line: failure.message) == nil {"
    )
    view_replacement = (
        "                    if conversation.isResting, !conversation.isWorking, !conversation.items.isEmpty {\n"
        "                        ReceiptRow(\n"
        "                            notice: Notice(\n"
        '                                id: "hermesnext-resting-state",\n'
        '                                kind: "receipt:moon.zzz",\n'
        '                                text: String(localized: "This chat was resting · it picks up where you left off")\n'
        "                            ),\n"
        "                            conversation: conversation\n"
        "                        )\n"
        "                        .transition(.opacity.animation(.smooth(duration: 0.25)))\n"
        "                    }\n"
        "                    // While a turn runs the card is about an earlier one, and its Try Again can't act yet.\n"
        "                    // A turn the app lost track of says so in its own header, with Reload.\n"
        "                    if let failure = conversation.turnError, !conversation.isWorking, LostTurn(line: failure.message) == nil {"
    )

    m_text = model_target.read_text()
    v_text = view_target.read_text()
    if any(m_text.count(exp) != 1 for exp, _ in model_patches) or v_text.count(view_expected) != 1:
        warning("resting & local items fix: anchor changed; keeping upstream")
        return False

    for exp, rep in model_patches:
        m_text = m_text.replace(exp, rep, 1)
    v_text = v_text.replace(view_expected, view_replacement, 1)
    model_target.write_text(m_text)
    view_target.write_text(v_text)
    return True


def apply_inspector_team_tab_fix(root):
    """Deduplicate Inspector team tabs, prune stale orphan team keys, fix infinite skeleton loading, and show localized missing-helper fallback in TeamView."""
    inspector_target = root / "App/Model/Inspector/InspectorModel.swift"
    team_view_target = root / "App/Views/Helpers/TeamViews.swift"
    if not inspector_target.is_file() or not team_view_target.is_file():
        warning("inspector team tab fix: source missing; keeping upstream")
        return False

    inspector_patches = [
        (
            """    /// Tabs saved before the Terminal listed every process had one tab per process.
    static func current(_ tabs: [InspectorTab]) -> [InspectorTab] {
        var seen: Set<String> = []
        return tabs.compactMap { tab in
            let tab = tab.kind == .terminal ? terminal : tab
            return seen.insert(tab.id).inserted ? tab : nil
        }
    }""",
            """    /// Tabs saved before the Terminal listed every process had one tab per process.
    /// HermesNext: also prune ephemeral `call-*` / `team-*` orphan keys and keep at most one `.team` tab.
    static func current(_ tabs: [InspectorTab]) -> [InspectorTab] {
        var seen: Set<String> = []
        let cleaned = tabs.compactMap { tab -> InspectorTab? in
            if tab.kind == .team && (tab.key.hasPrefix("call-") || tab.key.hasPrefix("team-")) {
                return nil
            }
            let tab = tab.kind == .terminal ? terminal : tab
            return seen.insert(tab.id).inserted ? tab : nil
        }
        let lastTeamID = cleaned.last(where: { $0.kind == .team })?.id
        return cleaned.filter { $0.kind != .team || $0.id == lastTeamID }
    }""",
        ),
        (
            """        ownTabs = InspectorTab.current(saved.tabs)
        selectedID = saved.selected.map { $0.hasPrefix("terminal:") ? InspectorTab.terminal.id : $0 }
        turnBase = saved.turnBase
    }""",
            """        ownTabs = InspectorTab.current(saved.tabs)
        let restoredSelected = saved.selected.map { $0.hasPrefix("terminal:") ? InspectorTab.terminal.id : $0 }
        if let restoredSelected, pins.contains(restoredSelected) || ownTabs.contains(where: { $0.id == restoredSelected }) {
            selectedID = restoredSelected
        } else {
            selectedID = ownTabs.last(where: { $0.kind == .team })?.id ?? tabs.first?.id
        }
        turnBase = saved.turnBase
        if ownTabs != saved.tabs || selectedID != saved.selected {
            save()
        }
    }""",
        ),
        (
            """    func openTeam(_ teamID: String) {
        conversation?.helpers.shownTeam = teamID
        open(.team, key: teamID, title: String(localized: "Team"))
    }""",
            """    func openTeam(_ teamID: String) {
        conversation?.helpers.shownTeam = teamID
        let targetID = "team:\\(teamID)"
        let staleTeamIDs = ownTabs.filter { $0.kind == .team && $0.id != targetID }.map(\\.id)
        for id in staleTeamIDs {
            ownTabs.removeAll { $0.id == id }
            hermesTabs.remove(id)
            unseenTabs.remove(id)
            detachedTabs.remove(id)
        }
        open(.team, key: teamID, title: String(localized: "Team"))
    }""",
        ),
    ]

    team_view_patches = [
        (
            "    private var team: HelperTeam? { store.team(id: teamID) }",
            """    private var team: HelperTeam? {
        if let exact = store.team(id: teamID) { return exact }
        if teamID.hasPrefix("call-") {
            return store.team(forCall: String(teamID.dropFirst(5)))
        }
        return nil
    }""",
        ),
        (
            """    @Environment(\\.inInspectorTab) private var inInspectorTab

    var body: some View {
        ScrollView {""",
            """    @Environment(\\.inInspectorTab) private var inInspectorTab
    @State private var loadFinished = false

    var body: some View {
        ScrollView {""",
        ),
        (
            """                if let team {
                    sections(team)
                } else {
                    SkeletonRows()
                        .frame(minHeight: 120, alignment: .top)
                }""",
            """                if let team {
                    sections(team)
                } else if loadFinished {
                    StateMessage(
                        symbol: "person.2",
                        title: String(localized: "Team unavailable"),
                        message: String(localized: "This helper team is no longer active or has no saved record."),
                        actionTitle: inInspectorTab ? String(localized: "Close Tab") : nil,
                        action: inInspectorTab ? { conversation.inspector.close("team:\\(teamID)") } : nil
                    )
                    .padding(.vertical, 20)
                } else {
                    SkeletonRows()
                        .frame(minHeight: 120, alignment: .top)
                }""",
        ),
        (
            "        .task { await store.loadStatus() }",
            """        .task(id: "\\(teamID)-\\(store.isConnected)") {
            await store.loadStatus()
            if let existing = team {
                if existing.topLevel.count < existing.total {
                    if store.isConnected {
                        await store.listSavedTrees()
                        await store.loadTree(delegationID: existing.id)
                    }
                    store.backfillFromTranscript(teamID: existing.id)
                }
                loadFinished = true
                return
            }
            guard store.isConnected else { return }
            loadFinished = false
            await store.reconcile()
            if team == nil {
                await store.listSavedTrees()
                await store.loadTree(delegationID: teamID)
            }
            if let loaded = team, loaded.topLevel.count < loaded.total {
                store.backfillFromTranscript(teamID: loaded.id)
            }
            loadFinished = true
        }
        .task(id: "\\(teamID)-\\(conversation.items.count)") {
            if let existing = team, existing.topLevel.count < existing.total {
                store.backfillFromTranscript(teamID: existing.id)
            }
        }""",
        ),
        (
            """                ForEach(helpers) { helper in
                    HelperCard(
                        helper: helper,
                        team: team,
                        store: store,
                        cellFill: cellFill,
                        open: { store.shownHelper = helper.id },
                        steer: { steer(helper, in: team) }
                    )
                }
            }
        }
    }""",
            """                ForEach(helpers) { helper in
                    HelperCard(
                        helper: helper,
                        team: team,
                        store: store,
                        cellFill: cellFill,
                        open: { store.shownHelper = helper.id },
                        steer: { steer(helper, in: team) }
                    )
                }
            }
        }
        let missing = max(0, team.total - top.count)
        if missing > 0 {
            Text(
                missing == 1
                    ? String(localized: "1 earlier helper finished while the app was away.")
                    : String(localized: "\\(missing) earlier helpers finished while the app was away.")
            )
            .font(.footnote)
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 14)
            .padding(.top, 6)
        }
    }""",
        ),
    ]

    i_text = inspector_target.read_text()
    t_text = team_view_target.read_text()
    if any(i_text.count(exp) != 1 for exp, _ in inspector_patches) or any(t_text.count(exp) != 1 for exp, _ in team_view_patches):
        warning("inspector team tab fix: anchor changed; keeping upstream")
        return False

    for exp, rep in inspector_patches:
        i_text = i_text.replace(exp, rep, 1)
    for exp, rep in team_view_patches:
        t_text = t_text.replace(exp, rep, 1)
    inspector_target.write_text(i_text)
    team_view_target.write_text(t_text)
    return True


def apply_helper_team_completeness_fix(root):
    """Merge fuller saved spawn trees into incomplete teams, avoid overwriting fuller archives, and backfill missing slots from delegate_task transcript results/arguments and async_delegation_complete notices."""
    tracker_target = root / "Packages/HermesKit/Sources/HermesKit/Helpers/HelperTracker.swift"
    store_target = root / "App/Model/HelperStore.swift"
    if not tracker_target.is_file() or not store_target.is_file():
        warning("helper team completeness fix: source missing; keeping upstream")
        return False

    tracker_patches = [
        (
            """    public mutating func load(tree: HelperTeam) {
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
    }""",
            """    public mutating func load(tree: HelperTeam) {
        if var existing = teams[tree.id] {
            if existing.isPartial {
                var merged = tree
                merged.callID = existing.callID ?? tree.callID
                merged.sessionID = existing.sessionID ?? tree.sessionID
                for id in existing.helpers.keys where tree.helpers[id] == nil { helperTeam[id] = nil }
                teams[tree.id] = merged
                for id in tree.helpers.keys { helperTeam[id] = tree.id }
                return
            }
            guard tree.helpers.count > existing.helpers.count || existing.topLevel.count < existing.total else { return }
            for helperID in tree.order {
                guard let helper = tree.helpers[helperID] else { continue }
                if existing.helpers[helperID] == nil {
                    existing.upsert(helper)
                    helperTeam[helperID] = tree.id
                }
            }
            if existing.savedPath == nil { existing.savedPath = tree.savedPath }
            if existing.startedAt == nil { existing.startedAt = tree.startedAt }
            if existing.finishedAt == nil { existing.finishedAt = tree.finishedAt }
            teams[tree.id] = existing
            return
        }
        insert(tree)
        for id in tree.helpers.keys { helperTeam[id] = tree.id }
    }

    /// Extracts helper goals from `delegate_task` result (`goals`, `results[*].goal/task/prompt`) or arguments (`tasks[*].goal/task/prompt`, `goals`, `goal`).
    public static func extractGoals(result: JSONValue?, arguments: JSONValue?) -> [String] {
        let resObj = Self.object(result)
        if case .array(let goalValues)? = resObj?["goals"] {
            let parsed = goalValues.compactMap(\\.stringValue).filter { !$0.isEmpty }
            if !parsed.isEmpty { return parsed }
        }
        if case .array(let resultValues)? = resObj?["results"] {
            let parsed = resultValues.compactMap { row -> String? in
                let text = row["goal"]?.stringValue ?? row["task"]?.stringValue ?? row["prompt"]?.stringValue
                return text.flatMap { $0.isEmpty ? nil : $0 }
            }
            if !parsed.isEmpty { return parsed }
        }
        let argObj = Self.object(arguments)
        if case .array(let taskValues)? = argObj?["tasks"] {
            let parsed = taskValues.compactMap { row -> String? in
                let text = row["goal"]?.stringValue ?? row["task"]?.stringValue ?? row["prompt"]?.stringValue
                return text.flatMap { $0.isEmpty ? nil : $0 }
            }
            if !parsed.isEmpty { return parsed }
        }
        if case .array(let argGoals)? = argObj?["goals"] {
            let parsed = argGoals.compactMap(\\.stringValue).filter { !$0.isEmpty }
            if !parsed.isEmpty { return parsed }
        }
        if let single = argObj?["goal"]?.stringValue, !single.isEmpty {
            return [single]
        }
        return []
    }

    /// Normalized prefix/substring match for helper goals that may be trimmed or truncated across sources.
    public static func goalsMatch(_ a: String, _ b: String) -> Bool {
        let na = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let nb = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !na.isEmpty, !nb.isEmpty else { return false }
        if na == nb { return true }
        let prefixLen = min(24, min(na.count, nb.count))
        if prefixLen >= 8, na.prefix(prefixLen) == nb.prefix(prefixLen) { return true }
        return na.contains(nb) || nb.contains(na)
    }

    /// Backfills missing top-level helpers from a stored `delegate_task` tool result and/or arguments
    /// when earlier helpers finished while the app was backgrounded or disconnected.
    @discardableResult
    public mutating func backfillFromDelegation(teamID: String, result: JSONValue?, arguments: JSONValue? = nil) -> Bool {
        guard var team = teams[teamID], team.topLevel.count < team.total else { return false }
        let object = Self.object(result)
        let goals = Self.extractGoals(result: object, arguments: arguments)
        guard !goals.isEmpty else { return false }
        let ids: [String] = if case .array(let idValues)? = object?["subagent_ids"] { idValues.compactMap(\\.stringValue) } else { [] }
        let count = max(Self.int(object?["count"]) ?? goals.count, goals.count, team.total)
        let existingIndices = Set(team.helpers.values.filter { $0.parentID == nil }.map(\\.taskIndex))
        var changed = false
        for (index, goal) in goals.enumerated() where !existingIndices.contains(index) {
            let helperID = index < ids.count && !ids[index].isEmpty ? ids[index] : "\\(teamID)-slot-\\(index)"
            guard team.helpers[helperID] == nil else { continue }
            var helper = Helper(
                id: helperID,
                goal: goal,
                taskIndex: index,
                taskCount: count,
                delegationID: teamID,
                status: team.isLive ? .queued : .completed,
                startedAt: nil
            )
            helper.endedUnseen = !team.isLive
            helper.acceptingSteer = false
            team.upsert(helper)
            helperTeam[helperID] = teamID
            changed = true
        }
        if changed {
            teams[teamID] = team
        }
        return changed
    }

    /// Backfills missing top-level helpers from a stored `async_delegation_complete` notice's
    /// `FinishedHelper` entries (preserving real goals, statuses, and summaries).
    @discardableResult
    public mutating func backfillFromFinishedHelpers(teamID: String, helpers finished: [FinishedHelper]) -> Bool {
        guard var team = teams[teamID], team.topLevel.count < team.total, !finished.isEmpty else { return false }
        let count = max(finished.count, team.total)
        var usedIndices = Set(team.helpers.values.filter { $0.parentID == nil }.map(\\.taskIndex))
        let existingGoals = team.topLevel.map(\\.goal).filter { !$0.isEmpty }
        var changed = false
        for (index, item) in finished.enumerated() {
            if !item.goal.isEmpty, existingGoals.contains(where: { Self.goalsMatch($0, item.goal) }) { continue }
            let slot: Int
            if !usedIndices.contains(index) {
                slot = index
            } else if let free = (0..<count).first(where: { !usedIndices.contains($0) }) {
                slot = free
            } else {
                continue
            }
            let helperID = "\\(teamID)-notice-\\(slot)"
            guard team.helpers[helperID] == nil else { continue }
            var status = HelperStatus(wire: item.status)
            if status.isLive { status = .completed }
            var helper = Helper(
                id: helperID,
                goal: item.goal,
                taskIndex: slot,
                taskCount: count,
                delegationID: teamID,
                status: status,
                startedAt: nil
            )
            if !item.result.isEmpty {
                if status.isFailure || status == .interrupted {
                    helper.failureText = item.result
                } else {
                    helper.summary = item.result
                }
            }
            helper.endedUnseen = false
            helper.acceptingSteer = false
            team.upsert(helper)
            helperTeam[helperID] = teamID
            usedIndices.insert(slot)
            changed = true
        }
        if changed {
            teams[teamID] = team
        }
        return changed
    }""",
        ),
    ]

    store_patches = [
        (
            "    @ObservationIgnored private var saving: Set<String> = []",
            "    @ObservationIgnored private var saving: Set<String> = []\n"
            "    @ObservationIgnored private var savedHelperCounts: [String: Int] = [:]",
        ),
        (
            """    private func save(_ team: HelperTeam) {
        guard team.savedPath == nil, !team.isPartial, !saving.contains(team.id), let client, let key = conversation?.sessionID else { return }
        saving.insert(team.id)
        Task {
            if team.all.contains(where: \\.endedUnseen) {
                await listSavedTrees()
                if savedTrees[team.id] != nil {
                    saving.remove(team.id)
                    return
                }
            }
            if let path = try? await client.save(team, sessionKey: key, label: team.id) {
                staged.markSaved(teamID: team.id, path: path)
                publishNow()
            }
            saving.remove(team.id)
        }
    }""",
            """    private func save(_ team: HelperTeam) {
        let alreadySavedCount = savedHelperCounts[team.id] ?? (team.savedPath != nil ? team.helpers.count : 0)
        guard alreadySavedCount < team.helpers.count, !team.isPartial, !saving.contains(team.id), let client, let key = conversation?.sessionID else { return }
        let isIncomplete = team.topLevel.count < team.total
        saving.insert(team.id)
        Task {
            if team.all.contains(where: \\.endedUnseen) || isIncomplete {
                await listSavedTrees()
                if let existing = savedTrees[team.id], existing.count >= team.helpers.count {
                    savedHelperCounts[team.id] = existing.count
                    saving.remove(team.id)
                    return
                }
            }
            if let path = try? await client.save(team, sessionKey: key, label: team.id) {
                savedHelperCounts[team.id] = team.helpers.count
                if !isIncomplete {
                    staged.markSaved(teamID: team.id, path: path)
                    publishNow()
                }
            }
            saving.remove(team.id)
        }
    }""",
        ),
        (
            """    func loadTree(delegationID: String) async {
        if let running = treeLoads[delegationID] {
            await running.value
            return
        }
        guard staged.team(id: delegationID).map(\\.isPartial) ?? true, let entry = savedTrees[delegationID], let client else { return }
        loadingTree = delegationID
        let task = Task { [weak self] in
            guard let team = try? await client.loadTree(path: entry.path, teamID: delegationID) else { return }
            self?.staged.load(tree: team)
            self?.publishNow()
        }
        treeLoads[delegationID] = task
        await task.value
        treeLoads[delegationID] = nil
        if loadingTree == delegationID { loadingTree = nil }
    }""",
            """    func loadTree(delegationID: String) async {
        if let running = treeLoads[delegationID] {
            await running.value
            return
        }
        let existing = staged.team(id: delegationID)
        guard let entry = savedTrees[delegationID], let client else { return }
        let needsLoad = existing.map { $0.isPartial || $0.topLevel.count < $0.total || entry.count > $0.helpers.count } ?? true
        guard needsLoad else { return }
        loadingTree = delegationID
        let task = Task { [weak self] in
            guard let team = try? await client.loadTree(path: entry.path, teamID: delegationID) else { return }
            self?.staged.load(tree: team)
            self?.publishNow()
        }
        treeLoads[delegationID] = task
        await task.value
        treeLoads[delegationID] = nil
        if loadingTree == delegationID { loadingTree = nil }
    }

    /// Backfills missing helper slots from the transcript's stored `delegate_task` tool calls
    /// and `async_delegation_complete` notices when earlier helpers finished while the app was away.
    func backfillFromTranscript(teamID: String) {
        guard let team = staged.team(id: teamID), team.topLevel.count < team.total, let items = conversation?.items else { return }
        var candidates: [(parsed: JSONValue?, arguments: JSONValue?)] = []
        var noticeBatches: [[FinishedHelper]] = []
        for item in items {
            switch item {
            case .assistant(let turn):
                for step in turn.steps {
                    guard case .tool(let tool) = step, tool.name == "delegate_task" else { continue }
                    let parsed = tool.output.flatMap { HelperTracker.object(.string($0)) }
                        ?? tool.result.flatMap { HelperTracker.object(.string($0)) }
                    let delegationID = parsed?["delegation_id"]?.stringValue
                    let matchesDelegation = delegationID == team.id
                    let matchesCall = team.callID != nil && tool.callID == team.callID
                    if matchesDelegation || matchesCall {
                        if staged.backfillFromDelegation(teamID: team.id, result: parsed, arguments: tool.arguments) {
                            publishNow()
                            if let updated = staged.team(id: team.id), updated.topLevel.count >= updated.total {
                                return
                            }
                        }
                    }
                    candidates.append((parsed: parsed, arguments: tool.arguments))
                }
            case .notice(let notice):
                let helpers = notice.work.compactMap { work -> FinishedHelper? in
                    if case .helper(let helper) = work { return helper }
                    return nil
                }
                if !helpers.isEmpty {
                    noticeBatches.append(helpers)
                }
            default:
                continue
            }
        }
        let existingGoals = (staged.team(id: team.id)?.topLevel ?? team.topLevel).map(\\.goal).filter { !$0.isEmpty }
        // Prefer `async_delegation_complete` notices because they include real helper statuses and summaries.
        for batch in noticeBatches.reversed() {
            let matchesCount = batch.count == team.total
            let matchesGoal = !existingGoals.isEmpty && batch.contains { item in
                existingGoals.contains { HelperTracker.goalsMatch($0, item.goal) }
            }
            if matchesGoal || (matchesCount && noticeBatches.count == 1) {
                if staged.backfillFromFinishedHelpers(teamID: team.id, helpers: batch) {
                    publishNow()
                    if let updated = staged.team(id: team.id), updated.topLevel.count >= updated.total {
                        return
                    }
                }
            }
        }
        // Fall back to `delegate_task` candidates matched by normalized goal prefix/substring.
        for candidate in candidates.reversed() {
            let goals = HelperTracker.extractGoals(result: candidate.parsed, arguments: candidate.arguments)
            guard goals.count == team.total else { continue }
            let matchesGoal = !existingGoals.isEmpty && goals.contains { goal in
                existingGoals.contains { HelperTracker.goalsMatch($0, goal) }
            }
            if matchesGoal || candidates.count == 1 {
                if staged.backfillFromDelegation(teamID: team.id, result: candidate.parsed, arguments: candidate.arguments) {
                    publishNow()
                    return
                }
            }
        }
    }""",
        ),
    ]

    tr_text = tracker_target.read_text()
    st_text = store_target.read_text()
    if any(tr_text.count(exp) != 1 for exp, _ in tracker_patches) or any(st_text.count(exp) != 1 for exp, _ in store_patches):
        warning("helper team completeness fix: anchor changed; keeping upstream")
        return False

    for exp, rep in tracker_patches:
        tr_text = tr_text.replace(exp, rep, 1)
    for exp, rep in store_patches:
        st_text = st_text.replace(exp, rep, 1)
    tracker_target.write_text(tr_text)
    store_target.write_text(st_text)
    return True



def apply_model_settings_fix(root):
    """Fix model & reasoning settings: actually switch back to Gateway default on live sessions, send clamped effectiveEffort, and persist EffortMenu picks."""
    conv_target = root / "App/Model/ConversationModel.swift"
    composer_target = root / "App/Views/Composer/ComposerView.swift"
    if not conv_target.is_file() or not composer_target.is_file():
        warning("model settings fix: source missing; keeping upstream")
        return False

    conv_patches = [
        (
            "            reasoningEffort: reasoningEffort?.rawValue, cwd: cwd, title: newChatTitle",
            "            reasoningEffort: effectiveEffort?.rawValue, cwd: cwd, title: newChatTitle",
        ),
        (
            "        appliedRunSettings = RunSettings(model: model, effort: reasoningEffort)",
            "        appliedRunSettings = RunSettings(model: model, effort: effectiveEffort)",
        ),
        (
            """    /// The chat's model and reasoning effort, set on its gateway session when they change.
    private func applyRunSettings(runtime: String, roster: BotRoster) async {
        let wanted = RunSettings(model: model, effort: reasoningEffort)
        guard wanted != appliedRunSettings else {
            // The turn goes with what the session already has, the gateway's default included, so a
            // pick made here is settled and the chat follows other devices again.
            modelFollow.sent(appliedRunSettings?.model)
            return
        }
        let previous = appliedRunSettings
        var applied = wanted
        // A switch the gateway didn't take leaves the chat with what it had, and says so: the
        // message still goes (`docs/errors.md` §15.2).
        var notApplied: [(setting: String, error: any Error)] = []
        if let model, model != previous?.model {
            var result: JSONValue?
            do {
                result = try await roster.request("config.set", [
                    "session_id": .string(runtime), "key": .string("model"),
                    "value": .string("\\(model.model) --provider \\(model.provider)"),
                ])
            } catch {
                notApplied.append((model.shortName, error))
                applied.model = previous?.model
            }
            if result?["confirm_required"]?.boolValue == true {
                // Hermes held the switch back (an expensive model): this message goes with the model
                // the chat had, and the person decides about the new one.
                let message = result?["confirm_message"]?.stringValue ?? result?["warning"]?.stringValue ?? ""
                modelConfirmation = ModelConfirmation(selection: model, message: message)
                self.model = previous?.model
                applied.model = previous?.model
            }
        }
        if let reasoningEffort, reasoningEffort != previous?.effort {
            do {
                _ = try await roster.request("config.set", [
                    "session_id": .string(runtime), "key": .string("reasoning"), "value": .string(reasoningEffort.rawValue),
                ])
            } catch {
                notApplied.append((String(localized: "\\(reasoningEffort == .off ? "off" : reasoningEffort.rawValue) reasoning"), error))
                applied.effort = previous?.effort
            }
        }
        appliedRunSettings = applied
        modelFollow.sent(applied.model)
        if let first = notApplied.first {
            showBanner(Problem.runSettingNotApplied(first.setting, cause: problem(first.error, .backend)).withoutButtons)
        }
    }""",
            """    /// The chat's model and reasoning effort, set on its gateway session when they change.
    private func applyRunSettings(runtime: String, roster: BotRoster) async {
        let desiredEffort = effectiveEffort
        let wanted = RunSettings(model: model, effort: desiredEffort)
        guard wanted != appliedRunSettings else {
            // The turn goes with what the session already has, the gateway's default included, so a
            // pick made here is settled and the chat follows other devices again.
            modelFollow.sent(appliedRunSettings?.model)
            return
        }
        let previous = appliedRunSettings
        var applied = wanted
        // A switch the gateway didn't take leaves the chat with what it had, and says so: the
        // message still goes (`docs/errors.md` §15.2).
        var notApplied: [(setting: String, error: any Error)] = []
        // HermesNext: when switching back to "Gateway default" (`model == nil`) from an explicit
        // model, resolve the gateway's default model/provider so `config.set` actually resets it.
        let defaultSelection: ModelSelection? = workspace?.modelOptions.flatMap { options in
            guard let defaultModel = options.model, !defaultModel.isEmpty else { return nil }
            let defaultProvider = options.provider ?? options.providers.first(where: { $0.isCurrent })?.slug ?? ""
            return defaultProvider.isEmpty ? nil : ModelSelection(provider: defaultProvider, model: defaultModel)
        }
        let wireModel: ModelSelection? = model ?? (previous?.model != nil ? defaultSelection : nil)
        if model == nil && previous?.model != nil && wireModel == nil {
            // Gateway default model/provider is not yet loaded: keep previous applied model so the next turn retries.
            applied.model = previous?.model
        }
        if let wireModel, model != previous?.model, wireModel != previous?.model {
            var result: JSONValue?
            do {
                result = try await roster.request("config.set", [
                    "session_id": .string(runtime), "key": .string("model"),
                    "value": .string("\\(wireModel.model) --provider \\(wireModel.provider)"),
                ])
            } catch {
                notApplied.append((wireModel.shortName, error))
                applied.model = previous?.model
            }
            if result?["confirm_required"]?.boolValue == true {
                // Hermes held the switch back (an expensive model): this message goes with the model
                // the chat had, and the person decides about the new one.
                let message = result?["confirm_message"]?.stringValue ?? result?["warning"]?.stringValue ?? ""
                modelConfirmation = ModelConfirmation(selection: wireModel, message: message)
                self.model = previous?.model
                applied.model = previous?.model
            }
        }
        if let desiredEffort, desiredEffort != previous?.effort {
            do {
                _ = try await roster.request("config.set", [
                    "session_id": .string(runtime), "key": .string("reasoning"), "value": .string(desiredEffort.rawValue),
                ])
            } catch {
                notApplied.append((String(localized: "\\(desiredEffort == .off ? "off" : desiredEffort.rawValue) reasoning"), error))
                applied.effort = previous?.effort
            }
        }
        appliedRunSettings = applied
        modelFollow.sent(applied.model)
        if let first = notApplied.first {
            showBanner(Problem.runSettingNotApplied(first.setting, cause: problem(first.error, .backend)).withoutButtons)
        }
    }""",
        ),
    ]

    composer_expected = """    private var selection: Binding<ReasoningEffort?> {
        Binding(get: { conversation.effectiveEffort }, set: { conversation.reasoningEffort = $0 })
    }"""
    composer_replacement = """    private var selection: Binding<ReasoningEffort?> {
        Binding(get: { conversation.effectiveEffort }, set: {
            conversation.reasoningEffort = $0
            workspace.rememberModelChoice(conversation.model, effort: $0)
        })
    }"""

    c_text = conv_target.read_text()
    v_text = composer_target.read_text()
    if any(c_text.count(exp) != 1 for exp, _ in conv_patches) or v_text.count(composer_expected) != 1:
        warning("model settings fix: anchor changed; keeping upstream")
        return False

    for exp, rep in conv_patches:
        c_text = c_text.replace(exp, rep, 1)
    v_text = v_text.replace(composer_expected, composer_replacement, 1)
    conv_target.write_text(c_text)
    composer_target.write_text(v_text)
    return True


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=pathlib.Path, default=ROOT)
    parser.add_argument("--report", type=pathlib.Path)
    args = parser.parse_args()

    result = {
        "helper_team_dedup": apply_helper_team_dedup(args.root),
        "resting_and_local_items_fix": apply_resting_and_local_items_fix(args.root),
        "inspector_team_tab_fix": apply_inspector_team_tab_fix(args.root),
        "helper_team_completeness_fix": apply_helper_team_completeness_fix(args.root),
        "model_settings_fix": apply_model_settings_fix(args.root),
    }
    if args.report:
        args.report.parent.mkdir(parents=True, exist_ok=True)
        args.report.write_text(json.dumps(result, indent=2) + "\n")
    print(json.dumps(result))
    failed = [k for k, v in result.items() if not v]
    if failed:
        print("::error::HermesNext stability overlay failed: " + ", ".join(failed), file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
