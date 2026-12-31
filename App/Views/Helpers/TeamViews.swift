import HermesKit
import SwiftUI

/// Where helpers open, set by the chat for its layout (`docs/helpers.md` §3): pushed on iPhone
/// and iPad portrait, in the inspector on Mac and iPad landscape.
struct HelperNavigator: Equatable {
    /// The chat it opens helpers for, and where: one chat's navigator does the same whenever the
    /// chat is drawn again, so drawing it again (a keystroke in the composer) redraws no helper.
    let chat: ObjectIdentifier
    let opensInInspector: Bool
    var openTeam: (_ teamID: String) -> Void
    var openHelper: (_ helperID: String, _ teamID: String) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.chat == rhs.chat && lhs.opensInInspector == rhs.opensInInspector
    }
}

extension EnvironmentValues {
    @Entry var helperNavigator: HelperNavigator?
}

private extension View {
    /// A title only on a pushed page: in the inspector the window keeps the chat's.
    @ViewBuilder
    func pageTitle(_ title: String, isPage: Bool) -> some View {
        if isPage { navigationTitle(title) } else { self }
    }
}

// MARK: - In the turn

/// One turn's helpers: the helper cards where the delegation happened, live while they run and
/// once they end, or a summary row when a finished run's details are incomplete.
struct TurnTeams: View {
    let slots: [Slot]
    let turnIsWorking: Bool
    let store: HelperStore
    var suppressSummary = false

    @Environment(\.helperNavigator) private var navigator

    enum Slot: Identifiable {
        case team(HelperTeam)
        /// A past run not loaded yet: from the turn's stored `delegate_task` result.
        case stored(StoredDelegation)

        var id: String {
            switch self {
            case .team(let team): team.id
            case .stored(let stored): stored.delegationID
            }
        }
    }

    /// The turn's teams, by its `delegate_task` calls (live by call id, stored by delegation id),
    /// then any `extra` ones.
    static func slots(for turn: AssistantTurn, extra: [String], store: HelperStore) -> [Slot] {
        var seen = Set<String>()
        var slots: [Slot] = []
        for step in turn.steps {
            guard case .tool(let tool) = step, tool.name == "delegate_task" else { continue }
            let stored = StoredDelegation(tool: tool)
            let team = tool.callID.flatMap(store.team(forCall:)) ?? stored.flatMap { store.team(id: $0.delegationID) }
            if let team {
                if seen.insert(team.id).inserted { slots.append(.team(team)) }
            } else if let stored, seen.insert(stored.delegationID).inserted {
                slots.append(.stored(stored))
            }
        }
        for id in extra where !seen.contains(id) {
            if let team = store.team(id: id) {
                seen.insert(id)
                slots.append(.team(team))
            }
        }
        return slots
    }

    var body: some View {
        ForEach(slots) { slot in
            switch slot {
            case .team(let team):
                Group {
                    if team.isFinished, !HelperCards.canShow(team) {
                        if !suppressSummary {
                            TeamSummaryRow(count: team.everyone, duration: team.duration, failed: team.failedCount) {
                                navigator?.openTeam(team.id)
                            }
                        }
                    } else {
                        // One card per helper, live while it runs and the same card once it ends.
                        HelperCardList(team: team, openHelper: { navigator?.openHelper($0, team.id) },
                                    openTeam: { navigator?.openTeam(team.id) })
                    }
                }
                // Known only from its failures: the saved tree has everyone.
                .task(id: team.isPartial ? "\(team.id)-\(store.isConnected)" : "") {
                    guard team.isPartial else { return }
                    await store.listSavedTrees()
                    await store.loadTree(delegationID: team.id)
                }
            case .stored(let stored):
                StoredTeamRow(stored: stored, store: store, suppressSummary: suppressSummary)
            }
        }
    }
}

/// What the turn header says about its helpers: how many, and whether any still work.
struct HelperHeadline: Equatable {
    let count: Int
    let isWorking: Bool

    init?(_ slots: [TurnTeams.Slot]) {
        guard !slots.isEmpty else { return nil }
        var count = 0
        var working = false
        for slot in slots {
            switch slot {
            case .team(let team):
                count += team.everyone
                working = working || team.isLive
            case .stored(let stored):
                count += stored.count
            }
        }
        self.count = count
        isWorking = working
    }
}

/// A past turn's team before its saved tree is loaded: loads it on sight (`spawn_tree.list` once
/// for the chat, then `spawn_tree.load`).
private struct StoredTeamRow: View {
    let stored: StoredDelegation
    let store: HelperStore
    var suppressSummary = false

    @Environment(\.helperNavigator) private var navigator

    private var entry: SpawnTreeEntry? { store.savedTrees[stored.delegationID] }

    private var duration: TimeInterval? {
        guard let start = entry?.startedAt, let end = entry?.finishedAt else { return nil }
        return end.timeIntervalSince(start)
    }

    var body: some View {
        Group {
            if suppressSummary {
                Color.clear.frame(width: 0, height: 0)
            } else {
                TeamSummaryRow(
                    count: entry?.count ?? stored.count,
                    duration: duration,
                    failed: 0,
                    isLoading: store.loadingTree == stored.delegationID
                ) {
                    Task {
                        await store.loadTree(delegationID: stored.delegationID)
                        if store.team(id: stored.delegationID) != nil { navigator?.openTeam(stored.delegationID) }
                    }
                }
                // Hermes keeps no record of a run the app wasn't open for.
                .disabled(entry == nil)
            }
        }
        .task(id: "\(stored.delegationID)-\(store.isConnected)") {
            await store.listSavedTrees()
            await store.loadTree(delegationID: stored.delegationID)
        }
    }
}

// MARK: - Team page and inspector

/// Everyone on a team (`teamPage`, `macTeamInspector`): the switch that stops Hermes starting
/// more helpers, then a card per helper, running first.
struct TeamView: View {
    enum Style { case page, inspector }

    let store: HelperStore
    let conversation: ConversationModel
    let workspace: BotWorkspace
    let teamID: String
    let style: Style

    private var team: HelperTeam? { store.team(id: teamID) }

    private var cellFill: Color { style == .page ? Theme.groupedCell : Theme.sheetCell }

    private var title: String {
        guard let team else { return String(localized: "Team") }
        return team.everyone == 1 ? String(localized: "Team · 1 helper") : String(localized: "Team · \(team.everyone) helpers")
    }

    @Environment(\.inInspectorTab) private var inInspectorTab

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if style == .inspector, !inInspectorTab {
                    InspectorHeader(title: title, onClose: { store.shownTeam = nil })
                } else if inInspectorTab {
                    Text(title)
                        .font(.headline)
                        .foregroundStyle(Theme.primaryText)
                        .padding(.leading, 4)
                        .padding(.top, 4)
                        .accessibilityAddTraits(.isHeader)
                }
                pauseSwitch
                if let team {
                    sections(team)
                } else {
                    SkeletonRows()
                        .frame(minHeight: 120, alignment: .top)
                }
            }
            .padding(.horizontal, style == .page ? 16 : 12)
            .padding(.bottom, 24)
            .frame(maxWidth: style == .page ? 640 : .infinity)
            .frame(maxWidth: .infinity)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
        .background(style == .page ? Theme.groupedBackground : Color.clear)
        .pageTitle(title, isPage: style == .page)
        #if os(iOS)
        .toolbarTitleDisplayMode(style == .page ? .large : .inline)
        #endif
        .task { await store.loadStatus() }
        .helperStopAlert(store)
    }

    private var pauseSwitch: some View {
        VStack(alignment: .leading, spacing: 6) {
            // A switch on the trailing side, as in grouped settings on every platform.
            HStack {
                Text("Hermes can start more helpers")
                    .font(.body)
                    .foregroundStyle(Theme.primaryText)
                Spacer(minLength: 8)
                Toggle("Hermes can start more helpers", isOn: Binding(
                    get: { !(store.delegation?.paused ?? false) },
                    set: { store.setPaused(!$0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 46)
            .background(cellFill, in: RoundedRectangle(cornerRadius: style == .page ? 14 : 12, style: .continuous))
            .disabled(store.delegation == nil)
            if style == .page {
                Text(pauseFooter)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }
        }
        .accessibilityHint(pauseFooter)
    }

    /// The switch is the gateway's, not the chat's.
    private var pauseFooter: String {
        let limit = store.delegation?.maxConcurrentChildren ?? 10
        return String(localized: "Turn off to stop new helpers on \(workspace.bot.name); running ones finish. Up to \(limit) run at once.")
    }

    @ViewBuilder
    private func sections(_ team: HelperTeam) -> some View {
        let top = team.topLevel
        let groups: [(String, [Helper])] = [
            (String(localized: "Running"), top.filter { $0.status == .running }),
            (String(localized: "Waiting"), top.filter { $0.status == .queued }),
            (String(localized: "Finished"), top.filter(\.status.isFinished)),
        ]
        ForEach(groups, id: \.0) { name, helpers in
            if !helpers.isEmpty {
                if style == .page {
                    Text("\(name) · \(helpers.count)")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 14)
                        .padding(.top, 14)
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(helpers) { helper in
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
    }

    /// Steer opens the helper's own thread, where its own box takes the note; the main chat's
    /// box is never borrowed.
    private func steer(_ helper: Helper, in team: HelperTeam) {
        store.shownHelper = helper.id
    }
}

/// The inspector's own title row: the toolbar belongs to the chat.
struct InspectorHeader: View {
    let title: String
    var onBack: (() -> Void)?
    var onClose: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                }
                .buttonStyle(IconButtonStyle(size: 30))
                .accessibilityLabel("Back to Team")
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(Theme.primaryText)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "sidebar.right")
                }
                .buttonStyle(IconButtonStyle(size: 30))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityLabel("Hide Team")
                .help("Hide Team (⌥⌘T)")
            }
        }
        .padding(.leading, onBack == nil ? 4 : 0)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }
}

/// The Team inspector (Mac, iPad landscape): the team, or one helper in it.
struct TeamInspector: View {
    let store: HelperStore
    let conversation: ConversationModel
    let workspace: BotWorkspace

    var body: some View {
        Group {
            if let helperID = store.shownHelper, store.helper(helperID) != nil {
                HelperDetailView(store: store, conversation: conversation, workspace: workspace, helperID: helperID, style: .inspector)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if let teamID = store.shownTeam {
                TeamView(store: store, conversation: conversation, workspace: workspace, teamID: teamID, style: .inspector)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
        .animation(Theme.snappy, value: store.shownHelper)
    }
}

/// "● Running · 1:42" by the helper's number.
struct HelperStatusTag: View {
    let helper: Helper
    let team: HelperTeam

    private var color: Color {
        switch helper.status {
        case .running: Theme.warning
        case .completed: Theme.success
        case .queued, .interrupted: Theme.tertiaryText
        default: Theme.danger
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: helper.status == .running ? 1 : 86_400)) { context in
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text(now: context.date))
                    .font(.caption.weight(.medium).monospacedDigit())
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 22)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
    }

    private func text(now: Date) -> String {
        switch helper.status {
        case .queued: String(localized: "Waiting")
        case .running: HelperFormat.elapsed(helper, now: now).map { String(localized: "Running · \(HelperFormat.clock($0))") } ?? String(localized: "Running")
        case .completed: HelperFormat.elapsed(helper, now: now).map { String(localized: "Done · \(HelperFormat.clock($0))") } ?? String(localized: "Done")
        case .interrupted: String(localized: "Stopped")
        case .timeout: String(localized: "Timed out")
        default: String(localized: "Failed")
        }
    }
}
