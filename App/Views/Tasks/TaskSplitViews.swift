import HermesKit
import SwiftUI

/// Tasks on iPad and Mac (`screens/ipad/tasks.elyx` → `ipadTasks`, `screens/mac/tasks.elyx` →
/// `macTasks`, `docs/tasks.md` §4): the list beside the selected task's detail: prompt, schedule,
/// delivery, model, skills, then recent runs. Pause and Run Now float in a bottom glass bar on iPad
/// and sit in the toolbar on the Mac (Run Now the default button). The selected task is kept per
/// window.
struct TasksSplitView: View {
    let workspace: BotWorkspace
    let model: TasksModel
    let onCreate: () -> Void
    let togglePause: (CronJob) -> Void
    let runNow: (CronJob) -> Void
    /// Asks first (`docs/tasks.md` §1).
    let remove: (CronJob) -> Void

    @SceneStorage("tasks.selected") private var selectedID: String?
    #if os(macOS)
    @State private var hoveredID: String?
    #endif

    private var selected: CronJob? {
        selectedID.flatMap(model.job(id:)) ?? model.jobs.first
    }

    var body: some View {
        HStack(spacing: 0) {
            list
                #if os(macOS)
                // 340 pt, as `macTasks` has it; a narrow window takes it down to 240 pt so the
                // detail keeps its share (`docs/tasks.md` §4).
                .frame(minWidth: 240, idealWidth: 340, maxWidth: 340)
                #else
                // Half the room, between 240 and 360 pt: the detail keeps its share beside the
                // iPad's sidebar (`docs/tasks.md` §4).
                .frame(minWidth: 240, idealWidth: 360, maxWidth: 360)
                #endif
            Divider()
            Group {
                if let job = selected {
                    TaskDetailPane(job: job, model: model, workspace: workspace, togglePause: togglePause,
                                   runNow: runNow, remove: remove)
                        .id(job.id)
                } else {
                    ContentUnavailableView("No task selected", systemImage: "calendar.badge.clock")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.groupedBackground)
        }
        #if DEBUG
        .task(id: model.jobs.map(\.id)) {
            guard !model.jobs.isEmpty else { return }
            if let targetID = LaunchFlags.take("HERMES_TASK_OPEN"), model.job(id: targetID) != nil {
                selectedID = targetID
            }
        }
        #endif
        // The list and the detail draw their own large titles.
        .toolbar(removing: .title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let job = selected {
                ToolbarItem(placement: .topBarTrailing) {
                    TaskMoreMenu(job: job, canDelete: !model.isAdding(job), remove: remove)
                }
            }
        }
        #endif
        #if os(macOS)
        .toolbar {
            ToolbarItem {
                Button("New Task", systemImage: "plus", action: onCreate)
                    .help("New Task (⌘N)")
            }
            // Pushed to the trailing side, as the design has them.
            ToolbarSpacer(.flexible)
            if let job = selected {
                ToolbarItemGroup(placement: .automatic) {
                    Button(job.isPaused ? "Resume" : "Pause") { togglePause(job) }
                        .disabled(model.isAdding(job))
                    Button("Run Now") { runNow(job) }
                        .inkDefaultButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.isAdding(job) || model.starting.contains(job.id))
                    TaskMoreMenu(job: job, canDelete: !model.isAdding(job), onCreate: onCreate, remove: remove)
                }
            }
        }
        #endif
    }

    private var list: some View {
        ScrollView {
            // Lazy: only the rows in view are built, however many tasks the gateway has.
            LazyVStack(alignment: .leading, spacing: 8) {
                #if os(iOS)
                Text("Tasks")
                    .font(.largeTitle.weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                #else
                Text("Tasks")
                    .font(.title.weight(.bold))
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                    .accessibilityAddTraits(.isHeader)
                #endif
                ForEach(model.jobs) { job in
                    let isSelected = job.id == selected?.id
                    let isAdding = model.isAdding(job)
                    let diagnosis = diagnosis(for: job)
                    Button {
                        selectedID = job.id
                    } label: {
                        // No chevrons: the row selects, it doesn't go anywhere (`ipadTasks`, `macTasks`).
                        TaskRow(job: job, diagnosis: diagnosis, isAdding: isAdding,
                                isStarting: model.starting.contains(job.id), showsChevron: false)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(rowFill(job, isSelected: isSelected), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .onHover { inside in
                        if inside { hoveredID = job.id } else if hoveredID == job.id { hoveredID = nil }
                    }
                    #endif
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .contextMenu {
                        if !isAdding {
                            TaskActions(job: job, togglePause: togglePause, runNow: runNow, remove: remove)
                        }
                    }
                    .taskAccessibilityActions(job, isAdding: isAdding, togglePause: togglePause, runNow: runNow, remove: remove)
                }
                Text("Ask Hermes in any chat to add one.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Self.listBackground)
    }

    private func diagnosis(for job: CronJob) -> RoutineDeliveryDiagnosis {
        model.diagnosis(for: job, in: workspace)
    }

    private func rowFill(_ job: CronJob, isSelected: Bool) -> Color {
        if isSelected { return Theme.rowSelected }
        #if os(macOS)
        if hoveredID == job.id { return Theme.rowHover }
        #endif
        return Self.rowBackground
    }

    /// iPad: white cards on the grouped grey. Mac: plain rows on the window's white.
    #if os(macOS)
    private static let listBackground = Theme.canvas
    private static let rowBackground = Color.clear
    #else
    private static let listBackground = Theme.groupedBackground
    private static let rowBackground = Theme.groupedCell
    #endif
}

/// A task's row menu on every device: Run Now, Pause or Resume, Delete.
struct TaskActions: View {
    let job: CronJob
    let togglePause: (CronJob) -> Void
    let runNow: (CronJob) -> Void
    let remove: (CronJob) -> Void

    var body: some View {
        Button("Run Now", systemImage: "play.circle") { runNow(job) }
        Button(job.isPaused ? "Resume" : "Pause", systemImage: job.isPaused ? "play.circle" : "pause.circle") { togglePause(job) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { remove(job) }
    }
}

extension View {
    /// The row menu's actions for VoiceOver, which reads a row as one element.
    func taskAccessibilityActions(_ job: CronJob, isAdding: Bool, togglePause: @escaping (CronJob) -> Void,
                                  runNow: @escaping (CronJob) -> Void, remove: @escaping (CronJob) -> Void) -> some View {
        accessibilityActions {
            if !isAdding {
                Button("Run Now") { runNow(job) }
                Button(job.isPaused ? "Resume" : "Pause") { togglePause(job) }
                Button("Delete") { remove(job) }
            }
        }
    }
}

/// The … menu: New Task (on the Mac, where + isn't beside it), Delete Task.
private struct TaskMoreMenu: View {
    let job: CronJob
    let canDelete: Bool
    var onCreate: (() -> Void)?
    let remove: (CronJob) -> Void

    var body: some View {
        Menu {
            if let onCreate {
                Button("New Task…", systemImage: "plus", action: onCreate)
                Divider()
            }
            Button("Delete Task", systemImage: "trash", role: .destructive) { remove(job) }
                .disabled(!canDelete)
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("More")
        .help("More")
    }
}

/// The selected task: explicit timezone schedule, Wave 2D execution-vs-delivery diagnosis and
/// sanitized unsent repair draft, prompt, skills, and recent runs (each a chat). On iPhone it is
/// pushed over the list (`iphoneRoutinesDeliveryFailed`, `iphoneRoutinesAx5`); on iPad and Mac it
/// sits beside it (`ipadRoutinesLandscape`, `macRoutinesRepair`).
struct TaskDetailPane: View {
    let job: CronJob
    let model: TasksModel
    let workspace: BotWorkspace
    let togglePause: (CronJob) -> Void
    let runNow: (CronJob) -> Void
    /// Asks first (`docs/tasks.md` §1).
    let remove: (CronJob) -> Void
    /// iPhone: its own page, where Draft Repair opens a native sheet and Today's saved run sits
    /// directly beneath the repair card. On iPad and Mac the sanitized repair draft renders inline.
    var isPushed = false
    /// Optional custom handler so iPhone can pop the pushed detail route before switching to chat.
    var onStageRepairDraft: ((RoutineRepairDraft) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @ScaledMetric(relativeTo: .footnote) private var skillTile: CGFloat = 28
    @State private var runs: [CronRun]?
    @State private var runsFailed = false
    private enum SheetFollowUp {
        case showSheet(RoutineDetailSheet)
        case stageDraft(RoutineRepairDraft)
        case openBotRoutines(botName: String, focusTitle: String)
    }

    @State private var activeSheet: RoutineDetailSheet?
    @State private var pendingSheetFollowUp: SheetFollowUp?
    @State private var savedRunExpanded = false

    private var current: CronJob { model.job(id: job.id) ?? job }

    private var displayTitle: String {
        let (taggedBot, cleanTitle) = TasksModel.parseBotTag(name: current.name)
        return taggedBot != nil ? cleanTitle : current.name
    }

    private var runningProfile: String {
        workspace.bot.profileName ?? "default"
    }

    private var ownerDisplayName: String? {
        let (taggedBot, _) = TasksModel.parseBotTag(name: current.name)
        let target = RoutineDeliveryTarget.parse(current.deliver)
        let ownerProfile = taggedBot ?? target.targetProfile ?? runningProfile
        return workspace.roster?.bot(named: ownerProfile)?.title
    }

    private var diagnosis: RoutineDeliveryDiagnosis {
        model.diagnosis(
            for: current,
            runningProfile: runningProfile,
            ownerDisplayName: ownerDisplayName
        )
    }

    private var latestSavedRun: CronRun? {
        if let first = runs?.first, !first.isLive { return first }
        if let raw = model.latestRuns[current.id], !raw.isLive, !raw.ranWithoutOutput { return raw }
        return nil
    }

    private var horizontalPadding: CGFloat {
        #if os(macOS)
        26
        #else
        isPushed ? 20 : 22
        #endif
    }

    private func stageDraft(_ draft: RoutineRepairDraft) {
        if let onStageRepairDraft {
            onStageRepairDraft(draft)
        } else {
            model.stageRepairDraft(draft, in: workspace)
        }
    }

    private func handleSheetDismiss() {
        guard let next = pendingSheetFollowUp else { return }
        pendingSheetFollowUp = nil
        switch next {
        case .showSheet(let sheet):
            activeSheet = sheet
        case .stageDraft(let draft):
            stageDraft(draft)
        case .openBotRoutines(let botName, let focusTitle):
            workspace.roster?.routinesFocus = focusTitle
            workspace.roster?.routinesBot = botName
        }
    }

    var body: some View {
        chrome(scrollContent)
            .task(id: RunsTrigger(id: job.id, isRunning: current.isRunning)) { await loadRuns() }
            #if DEBUG
            .task(id: job.id) {
                if let sheet = LaunchFlags.take("HERMES_TASK_SHEET") {
                    switch sheet {
                    case "draft" where diagnosis.repairDraft != nil:
                        activeSheet = .draft
                    case "delivery":
                        activeSheet = .delivery
                    default:
                        break
                    }
                }
            }
            #endif
            #if os(iOS)
            // Pause / Run Now in a bottom glass bar over the scroll-edge fade.
            .safeAreaBar(edge: .bottom) { actions }
            #endif
            .sheet(item: $activeSheet, onDismiss: handleSheetDismiss) { sheet in
                switch sheet {
                case .draft:
                    if let draft = diagnosis.repairDraft {
                        RoutineRepairDraftSheet(
                            draft: draft,
                            onEditSetting: {
                                pendingSheetFollowUp = .showSheet(.delivery)
                                activeSheet = nil
                            },
                            onStageInChat: {
                                pendingSheetFollowUp = .stageDraft(draft)
                                activeSheet = nil
                            }
                        )
                    }
                case .delivery:
                    RoutineDeliverySettingSheet(
                        title: displayTitle,
                        diagnosis: diagnosis,
                        runningProfile: runningProfile,
                        workspace: workspace,
                        onOpenBotRoutines: { botName in
                            pendingSheetFollowUp = .openBotRoutines(botName: botName, focusTitle: displayTitle)
                            activeSheet = nil
                        },
                        onDraftRepair: diagnosis.repairDraft.map { _ in
                            {
                                pendingSheetFollowUp = .showSheet(.draft)
                                activeSheet = nil
                            }
                        }
                    )
                }
            }
    }

    private var scrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 16 : 14) {
                header
                if typeSize.isAccessibilitySize {
                    // AX5 (`iphoneRoutinesAx5`): Execution and Delivery cards lead immediately
                    // below the title + compact timezone subtitle, before metadata and prompt.
                    diagnosisCards
                    savedRunCardIfNeeded
                    RoutineScheduleTimezoneCard(diagnosis: diagnosis)
                } else {
                    RoutineScheduleTimezoneCard(diagnosis: diagnosis)
                    diagnosisCards
                    if !isPushed, diagnosis.kind == .deliveryFailed, let draft = diagnosis.repairDraft {
                        // iPad landscape & Mac (`ipadRoutinesLandscape`, `macRoutinesRepair`):
                        // sanitized unsent repair draft sits inline beside the task list.
                        RoutineRepairDraftCard(
                            draft: draft,
                            onEditSetting: { activeSheet = .delivery },
                            onStageInChat: { stageDraft(draft) }
                        )
                    }
                    savedRunCardIfNeeded
                }
                promptCard
                detailsCard
                if !current.skills.isEmpty {
                    skillsCard
                }
                TaskRunsSection(
                    runs: runs,
                    failed: runsFailed,
                    isConnected: workspace.roster?.isConnected == true,
                    total: current.runsCounted,
                    runningSince: current.runningSince,
                    timeZoneIdentifier: current.timezone
                ) { run in
                    TaskRuns.open(run, of: current, in: workspace)
                }
                if isPushed, model.isAdding(current) {
                    Text("Hermes is still adding this task.")
                        .font(.footnote)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(headerTitle)
                .font(typeSize.isAccessibilitySize ? .title2.weight(.bold) : .title.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if typeSize.isAccessibilitySize, let compactNext = diagnosis.nextRunCompactAX5 {
                Text(compactNext)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerTitle: String {
        #if os(macOS)
        if diagnosis.kind == .deliveryFailed {
            return "\(displayTitle) · \(String(localized: "Delivery failed"))"
        }
        #endif
        return displayTitle
    }

    @ViewBuilder
    private var diagnosisCards: some View {
        switch diagnosis.kind {
        case .deliveryFailed:
            RoutineDeliveryRepairCard(
                diagnosis: diagnosis,
                onReviewDelivery: { activeSheet = .delivery },
                onDraftRepair: { activeSheet = .draft },
                onReadSavedRun: latestSavedRun == nil ? nil : {
                    withAnimation(reduceMotion ? nil : Theme.snappy) {
                        savedRunExpanded.toggle()
                    }
                }
            )
        case .didNotStart, .executionFailed, .wrongProfile, .retryUncertain, .ranWithoutOutput:
            RoutineStatusTaxonomyRow(
                diagnosis: diagnosis,
                onPrimaryAction: taxonomyAction
            )
            if diagnosis.kind == .didNotStart || diagnosis.kind == .executionFailed {
                HStack(spacing: 12) {
                    if diagnosis.repairDraft != nil {
                        Button("Draft Repair", systemImage: "pencil.line") {
                            activeSheet = .draft
                        }
                        .cardButton()
                        .controlSize(.small)
                    }
                    if diagnosis.kind == .didNotStart {
                        SetupDocsLink(url: GatewaySetup.Docs.cronDelivery)
                    }
                }
            }
        case .scheduled where diagnosis.delivery.outcome == .unverified:
            RoutineStatusTaxonomyRow(
                diagnosis: diagnosis,
                onPrimaryAction: { activeSheet = .delivery }
            )
        case .running, .paused, .scheduled:
            EmptyView()
        }
    }

    private var taxonomyAction: (() -> Void)? {
        switch diagnosis.kind {
        case .wrongProfile:
            return { activeSheet = .draft }
        default:
            return nil
        }
    }

    @ViewBuilder
    private var savedRunCardIfNeeded: some View {
        if diagnosis.kind == .deliveryFailed, let saved = latestSavedRun {
            RoutineSavedOutputCard(
                run: saved,
                timeZoneIdentifier: current.timezone,
                isExpanded: savedRunExpanded,
                onToggleExpand: {
                    withAnimation(reduceMotion ? nil : Theme.snappy) {
                        savedRunExpanded.toggle()
                    }
                },
                onOpenChat: saved.sessionID == nil ? nil : {
                    TaskRuns.open(saved, of: current, in: workspace)
                }
            )
        }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompt")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Text(current.prompt.isEmpty ? String(localized: "No prompt") : current.prompt)
                .font(.callout)
                .foregroundStyle(Theme.primaryText)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
                }
        }
    }

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Details")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 8) {
                detailRow(String(localized: "Runs"), value: ScheduleText.humanize(current.scheduleDisplay))
                if let last = current.lastRunAt {
                    detailRow(String(localized: "Last run"), value: TaskTimes.label(last, timeZoneIdentifier: current.timezone))
                }
                if let completed = current.repeatCompleted, completed > 0 {
                    detailRow(String(localized: "Completed runs"), value: "\(completed)")
                }
                if let name = current.model {
                    detailRow(String(localized: "Model"), value: ModelNames.display(name))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
            }
        }
    }

    @ViewBuilder
    private func detailRow(_ label: String, value: String) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                Text(value)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                Text(value)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var skillsCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Skills")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(current.skills, id: \.self) { name in
                    Label {
                        Text(name)
                            .foregroundStyle(Theme.primaryText)
                    } icon: {
                        Image(systemName: SkillGlyph.symbol(name: name))
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.inkForeground)
                            .frame(width: skillTile, height: skillTile)
                            .background(Theme.ink, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
            }
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var actions: some View {
        let isStarting = model.starting.contains(current.id)
        let pause = current.isPaused ? String(localized: "Resume") : String(localized: "Pause")
        let pauseSymbol = current.isPaused ? "play" : "pause.fill"
        let run = isStarting ? String(localized: "Starting…") : String(localized: "Run Now")
        Group {
            if typeSize.isAccessibilitySize {
                // One above the other, full width: side by side, neither label fits (`taskDetailAx5`).
                VStack(spacing: 10) {
                    Button { togglePause(current) } label: {
                        Label(pause, systemImage: pauseSymbol).frame(maxWidth: .infinity)
                    }
                    .glassButton()
                    Button { runNow(current) } label: {
                        Label(run, systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .prominentGlassButton()
                    .disabled(isStarting)
                }
                .font(.body.weight(.semibold))
                .controlSize(.extraLarge)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            } else {
                PairedSheetButtons(
                    secondary: pause,
                    onSecondary: { togglePause(current) },
                    secondarySymbol: pauseSymbol,
                    primary: run, symbol: "play.fill",
                    primaryEnabled: !isStarting
                ) {
                    runNow(current)
                }
            }
        }
        .disabled(model.isAdding(current))
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
    }
    #endif

    /// iPhone: the page's title for the back menu and VoiceOver, drawn large in the scroll view,
    /// and the … menu at the top right (`iphoneRoutinesDeliveryFailed`).
    @ViewBuilder
    private func chrome(_ content: some View) -> some View {
        #if os(iOS)
        if isPushed {
            content
                .navigationTitle(displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(removing: .title)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        TaskMoreMenu(job: current, canDelete: !model.isAdding(current), remove: remove)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }

    /// The runs are read again when the task is another or a run starts or ends.
    private struct RunsTrigger: Equatable {
        let id: String
        let isRunning: Bool
    }

    private func loadRuns() async {
        if let loaded = await TaskRuns.load(job, model: model, workspace: workspace) {
            runs = loaded
            runsFailed = false
        } else {
            runsFailed = true
        }
    }
}

// MARK: - Wave 2D Routine Delivery Repair Views

/// Single sheet route for Task & Routine details so swapping between Delivery Settings and
/// Repair Draft always finishes dismissing the first sheet before presenting the next.
enum RoutineDetailSheet: Identifiable {
    case draft
    case delivery

    var id: Self { self }
}

/// Schedule & explicit IANA timezone metadata card (`blocks/polish-routines.elyx`
/// `routineScheduleTimezoneCard`).
struct RoutineScheduleTimezoneCard: View {
    let diagnosis: RoutineDeliveryDiagnosis

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var runningProfileLabel: String {
        if let mismatch = diagnosis.profileMismatch {
            return "@\(mismatch.runningProfile)"
        }
        return diagnosis.ownerLabel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            metadataRow(
                String(localized: "Next run"),
                value: diagnosis.nextRunLabel ?? String(localized: "Not scheduled"),
                emphasized: true
            )
            metadataRow(
                String(localized: "Runs in profile"),
                value: runningProfileLabel
            )
            metadataRow(
                String(localized: "Results go to"),
                value: diagnosis.deliveryTarget.displayLabel
            )
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
        }
        .accessibilityIdentifier("routine.scheduleTimezoneCard")
    }

    @ViewBuilder
    private func metadataRow(_ label: String, value: String, emphasized: Bool = false) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                Text(value)
                    .font(.footnote.weight(emphasized ? .semibold : .medium))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(label)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 8)
                Text(value)
                    .font(.footnote.weight(emphasized ? .semibold : .medium))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// Combined Execution-succeeded vs Delivery-failed repair card (`blocks/polish-routines.elyx`
/// `routineDeliveryRepair`, `screens/iphone/polish-routines-ax5.elyx` `iphoneRoutinesAx5`).
/// Keeps Execution (`Job ran and finished · output saved`) visibly separated from Delivery
/// (`Delivery failed · Results didn't arrive`) so a delivery failure is never mistaken for a
/// missed run.
struct RoutineDeliveryRepairCard: View {
    let diagnosis: RoutineDeliveryDiagnosis
    let onReviewDelivery: () -> Void
    let onDraftRepair: () -> Void
    var onReadSavedRun: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var formattedError: String? {
        guard let raw = diagnosis.delivery.rawError?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if raw.lowercased().hasPrefix("last_delivery_error:") {
            return raw
        }
        return "last_delivery_error: \(raw)"
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            ax5Layout
        } else {
            standardLayout
        }
    }

    private var standardLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            executionSection
            Rectangle()
                .fill(Theme.separator)
                .frame(height: 0.5)
                .accessibilityHidden(true)
            deliverySection
            if let formattedError {
                Text(formattedError)
                    .font(Theme.Typography.code)
                    .foregroundStyle(Theme.primaryText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
                    }
            }
            HStack(spacing: 8) {
                Button(action: onReviewDelivery) {
                    Label("Review Delivery", systemImage: "gearshape")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .inkFilledButton()
                .accessibilityIdentifier("routine.reviewDelivery.button")

                Button(action: onDraftRepair) {
                    Label("Draft Repair", systemImage: "pencil.line")
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 34)
                }
                .cardButton()
                .accessibilityIdentifier("routine.draftRepair.button")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .fill(Theme.groupedCell)
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                        .fill(Theme.warningTint.opacity(0.14))
                }
        }
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.warning, lineWidth: contrast == .increased ? 1.5 : 1)
        }
        .accessibilityIdentifier("routine.deliveryRepairCard")
    }

    @ViewBuilder
    private var executionSection: some View {
        let content = HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.success)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(diagnosis.execution.headline)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text(diagnosis.execution.detail)
                    .font(.caption)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)

        if let onReadSavedRun {
            Button(action: onReadSavedRun) { content }
                .buttonStyle(.plain)
                .accessibilityHint(Text("Reads the saved output inline"))
        } else {
            content
        }
    }

    private var deliverySection: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.warning)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(diagnosis.delivery.headline ?? String(localized: "Delivery failed · Results didn't arrive"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = diagnosis.delivery.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// AX5 (`iphoneRoutinesAx5`): separate Execution card (`success` border) above Delivery card
    /// (`1.5 pt warning` border) with full-width stacked wrapping buttons.
    private var ax5Layout: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(ax5ExecutionTitle)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.success)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
                Text("Output saved in Past runs")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.success, lineWidth: contrast == .increased ? 1.5 : 1)
            }
            .accessibilityElement(children: .combine)

            VStack(alignment: .leading, spacing: 10) {
                Text("Delivery failed")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                Text(ax5DeliveryBody)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                RoutineStackedActionButton(
                    title: String(localized: "Review Delivery"),
                    prominent: true,
                    action: onReviewDelivery
                )
                .accessibilityIdentifier("routine.reviewDelivery.button")
                RoutineStackedActionButton(
                    title: String(localized: "Draft Repair"),
                    prominent: false,
                    action: onDraftRepair
                )
                .accessibilityIdentifier("routine.draftRepair.button")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .fill(Theme.groupedCell)
                    .overlay {
                        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                            .fill(Theme.warningTint.opacity(0.14))
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                    .strokeBorder(Theme.warning, lineWidth: 1.5)
            }
            .accessibilityIdentifier("routine.deliveryRepairCard")
        }
    }

    private var ax5ExecutionTitle: String {
        if let ranAt = diagnosis.execution.ranAt {
            let compact = RoutineScheduleFormatter.compactTimeWithZone(
                ranAt,
                timeZoneIdentifier: diagnosis.resolvedTimeZone.isExplicitJobTimeZone ? diagnosis.resolvedTimeZone.identifier : nil
            )
            return "Job finished · \(compact)"
        }
        return String(localized: "Job finished")
    }

    private var ax5DeliveryBody: String {
        if let raw = diagnosis.delivery.rawError?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            let trimmed: String
            if raw.lowercased().hasPrefix("last_delivery_error:") {
                trimmed = String(raw.dropFirst("last_delivery_error:".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                trimmed = raw
            }
            let summary = trimmed.hasSuffix(".") ? trimmed : "\(trimmed)."
            return "\(summary) Not auto-retried."
        }
        let base = diagnosis.delivery.detail ?? String(localized: "Results didn't arrive.")
        let summary = base.hasSuffix(".") ? base : "\(base)."
        return "\(summary) Not auto-retried."
    }
}

/// Full-width wrapping action button for AX5 (`blocks/polish-routines.elyx` & `iphoneRoutinesAx5`):
/// `width: 100%`, `corner-radius: 22 pt`, `padding: [14 pt, 16 pt]`, centered wrapping label.
struct RoutineStackedActionButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(prominent ? Theme.inkForeground : Theme.primaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .padding(.horizontal, 16)
                .background(
                    prominent ? Theme.ink : Theme.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }
}

/// Distinct status taxonomy row/card (`blocks/polish-routines.elyx` `routineFailureTaxonomy`):
/// Failed start (`danger`), Ran without output (neutral `surface`), Wrong profile (`caution` +
/// `Fix`), and Retry uncertainty (`caution`, never auto-retried).
struct RoutineStatusTaxonomyRow: View {
    let diagnosis: RoutineDeliveryDiagnosis
    var onPrimaryAction: (() -> Void)?

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    private var symbol: String {
        switch diagnosis.kind {
        case .didNotStart, .executionFailed: "exclamationmark.circle.fill"
        case .ranWithoutOutput: "checkmark"
        case .wrongProfile: "exclamationmark.triangle.fill"
        case .retryUncertain: "clock.badge.exclamationmark"
        case .deliveryFailed: "exclamationmark.triangle.fill"
        default: "exclamationmark.triangle.fill"
        }
    }

    private var glyphColor: Color {
        switch diagnosis.kind {
        case .didNotStart, .executionFailed: Theme.danger
        case .ranWithoutOutput: Theme.secondaryText
        case .wrongProfile, .retryUncertain: Theme.caution
        case .deliveryFailed: Theme.warning
        default: Theme.caution
        }
    }

    private var fillColor: Color {
        switch diagnosis.kind {
        case .didNotStart, .executionFailed: Theme.dangerWash
        case .ranWithoutOutput: Theme.surface
        case .wrongProfile, .retryUncertain: Theme.cautionTint
        case .deliveryFailed: Theme.warningTint
        default: Theme.cautionTint
        }
    }

    private var borderColor: Color {
        switch diagnosis.kind {
        case .didNotStart, .executionFailed: Theme.dangerBorder
        case .ranWithoutOutput: Theme.hairline
        case .wrongProfile, .retryUncertain: Theme.caution
        case .deliveryFailed: Theme.warning
        default: Theme.caution
        }
    }

    private var titleText: String {
        if diagnosis.kind == .scheduled, diagnosis.delivery.outcome == .unverified {
            return diagnosis.delivery.headline ?? String(localized: "Delivery unverified")
        }
        return diagnosis.headline
    }

    private var detailText: String? {
        if diagnosis.kind == .scheduled, diagnosis.delivery.outcome == .unverified {
            let targets = diagnosis.delivery.unverifiedTargets.joined(separator: ", ")
            if targets.isEmpty { return diagnosis.delivery.detail }
            return "\(diagnosis.delivery.detail ?? "") (\(targets))"
        }
        return diagnosis.detail
    }

    private var actionTitle: String? {
        if diagnosis.kind == .wrongProfile {
            return diagnosis.profileMismatch?.fixActionTitle ?? String(localized: "Fix")
        }
        if diagnosis.kind == .scheduled, diagnosis.delivery.outcome == .unverified {
            return String(localized: "Review")
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(glyphColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(titleText)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                    if let detailText, !detailText.isEmpty {
                        Text(detailText)
                            .font(.caption)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !typeSize.isAccessibilitySize, let actionTitle, let onPrimaryAction {
                    Button(actionTitle, action: onPrimaryAction)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .buttonStyle(.plain)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .accessibilityIdentifier("routine.taxonomyAction.button")
                }
            }
            if typeSize.isAccessibilitySize, let actionTitle, let onPrimaryAction {
                RoutineStackedActionButton(title: actionTitle, prominent: false, action: onPrimaryAction)
                    .accessibilityIdentifier("routine.taxonomyAction.button")
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fillColor, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(borderColor, lineWidth: contrast == .increased ? 1 : 0.5)
        }
        .accessibilityElement(children: onPrimaryAction == nil ? .combine : .contain)
        .accessibilityIdentifier("routine.taxonomyRow.\(diagnosis.tone.rawValue)")
    }
}

/// Today's saved run inline preview card (`screens/iphone/polish-routines.elyx` `savedOutputNote`),
/// shown below `RoutineDeliveryRepairCard` so people can read the saved run right away.
struct RoutineSavedOutputCard: View {
    let run: CronRun
    var timeZoneIdentifier: String?
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    var onOpenChat: (() -> Void)?

    @Environment(\.colorSchemeContrast) private var contrast

    private var heading: String {
        guard let startedAt = run.startedAt else { return String(localized: "Saved run") }
        let compact = RoutineScheduleFormatter.compactTimeWithZone(
            startedAt,
            timeZoneIdentifier: timeZoneIdentifier
        )
        let resolved = RoutineScheduleFormatter.resolveTimeZone(ianaIdentifier: timeZoneIdentifier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = resolved.timeZone
        if calendar.isDateInToday(startedAt) {
            return "Today's saved run · \(compact)"
        }
        return "Latest saved run · \(compact)"
    }

    private var summaryLine: String {
        let base = run.summary ?? String(localized: "Saved output available")
        if isExpanded { return base }
        #if os(macOS)
        return "\(base) · Click to read inline"
        #else
        return "\(base) · Tap to read inline"
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onToggleExpand) {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(heading)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                            .monospacedDigit()
                            .fixedSize(horizontal: false, vertical: true)
                        Text(summaryLine)
                            .font(.caption)
                            .foregroundStyle(isExpanded ? Theme.primaryText : Theme.secondaryText)
                            .lineLimit(isExpanded ? nil : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(Text(isExpanded ? "Collapses the saved output" : "Reads the saved output inline"))

            if isExpanded, let onOpenChat {
                Button("Open Run in Chats", systemImage: "bubble.left.and.bubble.right", action: onOpenChat)
                    .font(.caption.weight(.semibold))
                    .cardButton()
                    .controlSize(.small)
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
        }
        .accessibilityIdentifier("routine.savedOutputCard")
    }
}

/// Prefilled, sanitized, strictly unsent repair draft card (`blocks/polish-routines.elyx`
/// `routineRepairDraftCard`). Never auto-sends diagnostics and never auto-reruns a job.
struct RoutineRepairDraftCard: View {
    let draft: RoutineRepairDraft
    let onEditSetting: () -> Void
    let onStageInChat: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    Text(draft.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    TagLabel(title: draft.badge, style: .neutral)
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    Text(draft.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.primaryText)
                    Spacer(minLength: 8)
                    TagLabel(title: draft.badge, style: .neutral)
                }
            }

            Text(draft.body)
                .font(.footnote)
                .foregroundStyle(Theme.primaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
                }

            Text(draft.guarantee)
                .font(.caption2)
                .foregroundStyle(Theme.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)

            if typeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    RoutineStackedActionButton(title: String(localized: "Stage in Chat"), prominent: true, action: onStageInChat)
                        .accessibilityIdentifier("routine.stageInChat.button")
                    RoutineStackedActionButton(title: String(localized: "Edit Setting"), prominent: false, action: onEditSetting)
                        .accessibilityIdentifier("routine.editSetting.button")
                }
            } else {
                HStack(spacing: 8) {
                    Button(action: onEditSetting) {
                        Text("Edit Setting")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .cardButton()
                    .accessibilityIdentifier("routine.editSetting.button")

                    Button(action: onStageInChat) {
                        Text("Stage in Chat")
                            .font(.footnote.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .inkFilledButton()
                    .accessibilityIdentifier("routine.stageInChat.button")
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
                .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
        }
        .accessibilityIdentifier("routine.repairDraftCard")
    }
}

/// Native sheet hosting `RoutineRepairDraftCard` (`screens/iphone/polish-routines.elyx`
/// `iphoneRoutinesRepairDraft`). Dismissible at any point; never auto-sends or auto-reruns.
struct RoutineRepairDraftSheet: View {
    let draft: RoutineRepairDraft
    let onEditSetting: () -> Void
    let onStageInChat: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 14) {
            RoutineRepairDraftCard(
                draft: draft,
                onEditSetting: onEditSetting,
                onStageInChat: onStageInChat
            )
            HStack {
                Spacer()
                Button("Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 440, idealWidth: 480)
        .fixedSize(horizontal: false, vertical: true)
        #else
        ScrollView {
            RoutineRepairDraftCard(
                draft: draft,
                onEditSetting: onEditSetting,
                onStageInChat: onStageInChat
            )
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 16)
        }
        .background(Theme.sheetBackground)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

/// Scoped delivery & profile review sheet opened by `Review Delivery` or `Edit Setting`.
struct RoutineDeliverySettingSheet: View {
    let title: String
    let diagnosis: RoutineDeliveryDiagnosis
    let runningProfile: String
    var workspace: BotWorkspace?
    var onOpenBotRoutines: ((String) -> Void)?
    var onDraftRepair: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    private var matchingBotName: String? {
        guard let roster = workspace?.roster, roster.isConnected else { return nil }
        let candidate = diagnosis.profileMismatch?.targetProfile
            ?? diagnosis.deliveryTarget.targetProfile
            ?? (runningProfile != "default" ? runningProfile : nil)
        guard let candidate, roster.bot(named: candidate) != nil else { return nil }
        return candidate
    }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 16) {
            Text("Delivery settings")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
            sheetContent
            HStack {
                Spacer()
                Button("Done", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(minWidth: 460, idealWidth: 500)
        #else
        NavigationStack {
            sheetContent
                .navigationTitle("Delivery settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .close) { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
    }

    private var sheetContent: some View {
        Form {
            Section("Routine") {
                LabeledContent("Name", value: title)
                LabeledContent("Next run", value: diagnosis.nextRunLabel ?? String(localized: "Not scheduled"))
                LabeledContent("Running profile", value: "@\(runningProfile)")
                if let mismatch = diagnosis.profileMismatch {
                    LabeledContent("Target profile", value: mismatch.targetOwnerLabel)
                }
            }
            Section("Delivery target") {
                LabeledContent("Destination", value: diagnosis.deliveryTarget.displayLabel)
                LabeledContent("Raw target") {
                    Text(diagnosis.deliveryTarget.raw)
                        .font(Theme.Typography.code)
                        .textSelection(.enabled)
                }
                if !diagnosis.delivery.unverifiedTargets.isEmpty {
                    LabeledContent("Unverified", value: diagnosis.delivery.unverifiedTargets.joined(separator: ", "))
                }
            }
            if let error = diagnosis.delivery.rawError, !error.isEmpty {
                Section {
                    Text(error)
                        .font(Theme.Typography.code)
                        .foregroundStyle(Theme.primaryText)
                        .textSelection(.enabled)
                } header: {
                    Text("Delivery error")
                } footer: {
                    Text("The routine completed normally and its output is saved. Update this delivery target in Hermes or switch delivery to Bot Chat.")
                }
            }
            Section("Fix options") {
                if let onOpenBotRoutines, let botName = matchingBotName, let roster = workspace?.roster {
                    Button {
                        onOpenBotRoutines(botName)
                    } label: {
                        Label("Open \(roster.bot(named: botName)?.title ?? botName) Routines", systemImage: "alarm")
                    }
                }
                if let onDraftRepair {
                    Button(action: onDraftRepair) {
                        Label("Review Unsent Repair Draft", systemImage: "pencil.line")
                    }
                }
                SetupDocsLink(url: GatewaySetup.Docs.cronDelivery)
            }
        }
        .formStyle(.grouped)
        .accessibilityIdentifier("routine.deliverySettingSheet")
    }
}

#if DEBUG
/// Debug-only sheet (`-HERMES_TASK_SHEET taxonomy`) displaying all four distinct non-delivery
/// routine states (`screens/iphone/polish-routines.elyx` `iphoneRoutinesFailureStates`) together.
struct RoutineTaxonomyDebugSheet: View {
    let jobs: [CronJob]
    let model: TasksModel
    let workspace: BotWorkspace

    @Environment(\.dismiss) private var dismiss

    private var diagnoses: [RoutineDeliveryDiagnosis] {
        let profile = workspace.bot.profileName ?? "default"
        let kinds: [RoutineStatusKind] = [.didNotStart, .ranWithoutOutput, .wrongProfile, .retryUncertain]
        var result: [RoutineDeliveryDiagnosis] = []
        for targetKind in kinds {
            if let match = jobs.lazy.map({ job -> RoutineDeliveryDiagnosis in
                model.diagnosis(for: job, in: workspace)
            }).first(where: { $0.kind == targetKind }) {
                result.append(match)
            } else if targetKind == .retryUncertain, let base = jobs.first {
                result.append(RoutineDeliveryDiagnosis.diagnose(
                    job: base,
                    runningProfile: profile,
                    refusal: .gatewayDidNotAnswer
                ))
            }
        }
        return result
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Routine status taxonomy")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Theme.primaryText)
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(diagnoses.enumerated()), id: \.offset) { _, diag in
                            RoutineStatusTaxonomyRow(
                                diagnosis: diag,
                                onPrimaryAction: diag.kind == .wrongProfile ? {} : nil
                            )
                        }
                    }
                }
                .padding(20)
            }
            .background(Theme.groupedBackground)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}
#endif

/// A task's recent runs, each a chat (`runHistory`), in the task's detail on every device. The run
/// going on now leads them (`docs/tasks.md` §4).
struct TaskRunsSection: View {
    /// Nil until they're read.
    let runs: [CronRun]?
    let failed: Bool
    let isConnected: Bool
    /// How many times the task has run, the run going on now included, when Hermes counts
    /// (`CronJob.runsCounted`).
    let total: Int?
    /// When the run going on now started (`live_execution`).
    var runningSince: Date?
    /// Optional IANA timezone identifier for explicit run timestamps.
    var timeZoneIdentifier: String?
    let open: (CronRun) -> Void

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        if let runs = runs.map({ CronRun.withLiveRun($0, runningSince: runningSince) }), !runs.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent runs · \(count(runs))")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                        if index > 0 {
                            Divider()
                                .padding(.leading, 36)
                        }
                        Group {
                            if run.isLive, run.sessionID == nil {
                                // Its chat isn't listed yet: nothing to open, but nothing wrong either.
                                RunRow(run: run, opens: false, timeZoneIdentifier: timeZoneIdentifier)
                            } else {
                                Button {
                                    open(run)
                                } label: {
                                    RunRow(run: run, opens: run.sessionID != nil, timeZoneIdentifier: timeZoneIdentifier)
                                }
                                .buttonStyle(.plain)
                                .disabled(run.sessionID == nil)
                            }
                        }
                        .padding(.vertical, 10)
                        .padding(.horizontal, 14)
                    }
                }
                .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.hairline, lineWidth: contrast == .increased ? 1 : 0.5)
                }
                #if os(macOS)
                Text("Each run is a chat; click one to read it or continue it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 4)
                #else
                Text("Each run is a chat; tap one to read it or continue it.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 4)
                #endif
            }
        } else if runs == nil, !failed, isConnected {
            VStack(alignment: .leading, spacing: 8) {
                Text("Recent runs")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.secondaryText)
                SkeletonRows(count: 2)
                    .accessibilityLabel(Text("Loading runs"))
                    .padding(14)
                    .background(Theme.groupedCell, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
        }
    }

    /// Every run Hermes counts, or the ones shown when it doesn't count.
    private func count(_ shown: [CronRun]) -> Int {
        total ?? shown.count
    }
}

enum TaskRuns {
    /// The run history lives on the Bot Mode dashboard. Most runs of a frequent task say nothing,
    /// so it asks for Hermes's most and keeps the ones with something in them (`docs/tasks.md` §5).
    /// Records the newest raw run on `model` before filtering so Wave 2D diagnosis sees silent
    /// runs and durations accurately. Nil when they can't be read.
    static func load(_ job: CronJob, model: TasksModel, workspace: BotWorkspace) async -> [CronRun]? {
        // A new task has no runs, and no id on the gateway yet.
        if model.isAdding(job) { return [] }
        guard let roster = workspace.roster, roster.isConnected else { return nil }
        guard let all = try? await roster.cronRuns(jobID: job.id, profile: workspace.bot.profileName, limit: 100) else { return nil }
        model.recordLatestRun(all.first, for: job.id)
        return ScheduledRuns.shown(all)
    }

    /// Opens a run in Chats, like any chat; it isn't listed there (`docs/tasks.md` §1).
    static func open(_ run: CronRun, of job: CronJob, in workspace: BotWorkspace) {
        open(run, titled: job.name, in: workspace)
    }

    /// Opens a run titled after its task or routine.
    static func open(_ run: CronRun, titled title: String, in workspace: BotWorkspace) {
        guard let id = run.sessionID else { return }
        var session = HermesSession.opened(id: id)
        session.title = title
        session.source = SessionSearch.taskSource
        session.startedAt = run.startedAt
        // An opened run with no count would be taken for an empty one.
        session.messageCount = run.messageCount
        workspace.sidebarMode = .chats
        workspace.open(session)
    }
}

/// One run (`runRow`, `runRowFailed`, `runRowRunning`): how it went, when and how long, what it
/// said. A run that opens as a chat ends in a chevron; one read in place (`runRowReadOnly`) expands
/// to its whole reply (`runRowExpanded`, `docs/tasks.md` §5). The run going on now counts its time
/// up and says so in a line that shimmers (`docs/chat.md` §4a).
struct RunRow: View {
    let run: CronRun
    /// The routine it belongs to, on a list of every routine's runs.
    var routine: String?
    var opens: Bool
    /// Optional IANA timezone identifier for explicit run timestamps.
    var timeZoneIdentifier: String?
    /// What it said, read from the run's chat: Hermes's row carries only a preview of the prompt.
    var reply: String?
    /// Reading `reply`: the line is a placeholder until it comes.
    var isReading = false
    /// All of it, not one line.
    var isExpanded = false

    var body: some View {
        if run.isLive, let start = run.startedAt {
            TimelineView(.periodic(from: start, by: 1)) { context in
                row(now: context.date)
            }
        } else {
            row(now: .now)
        }
    }

    private func row(now: Date) -> some View {
        HStack(alignment: isExpanded ? .top : .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.body)
                .foregroundStyle(run.isLive ? Theme.secondaryText : run.failed ? Theme.danger : Theme.success)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(now: now))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Theme.primaryText)
                    .monospacedDigit()
                if run.isLive {
                    ShimmerText(text: String(localized: "Running now"), font: .footnote, tone: .row)
                } else if let line {
                    Text(line)
                        .font(.footnote)
                        .foregroundStyle(run.failed ? Theme.danger : isExpanded ? Theme.primaryText : Theme.secondaryText)
                        .lineLimit(isExpanded ? nil : 1)
                        .redacted(reason: isReading ? .placeholder : [])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if opens {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.tertiaryText)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityText(now: now)))
    }

    private var symbol: String {
        if run.isLive { return "clock" }
        return run.failed ? "xmark.circle.fill" : "checkmark.circle.fill"
    }

    /// What it said, or what went wrong.
    var line: String? { run.failed ? (run.error ?? reply ?? run.summary) : (reply ?? run.summary) }

    /// "Today 07:30 CET · 18s", after the routine's name when there is one; the run going on now
    /// counts up to `now`.
    private func title(now: Date) -> String {
        var parts: [String] = []
        if let routine { parts.append(routine) }
        if let start = run.startedAt {
            parts.append(TaskTimes.label(start, timeZoneIdentifier: timeZoneIdentifier))
        }
        if run.isLive, let start = run.startedAt {
            parts.append(TaskTimes.duration(now.timeIntervalSince(start)))
        } else if let duration = run.duration {
            parts.append(RoutineScheduleFormatter.durationLabel(duration))
        }
        return parts.joined(separator: " · ")
    }

    private func accessibilityText(now: Date) -> String {
        let title = title(now: now)
        if run.isLive { return String(localized: "Running now, \(title)") }
        let outcome = run.failed ? String(localized: "Failed") : String(localized: "Finished")
        // Tasks reads what the run said; a routine's row keeps its outcome and time, as an
        // expanded one would read out the whole reply.
        guard routine == nil, let line, !isReading else { return "\(outcome), \(title)" }
        return "\(outcome), \(title), \(line)"
    }
}

enum TaskTimes {
    /// Explicit local timestamp with timezone abbreviation, e.g. `"Today 07:30 CET"`.
    static func label(_ date: Date, timeZoneIdentifier: String? = nil) -> String {
        let resolved = RoutineScheduleFormatter.resolveTimeZone(ianaIdentifier: timeZoneIdentifier)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = resolved.timeZone
        let clockAndZone = RoutineScheduleFormatter.compactTimeWithZone(
            date,
            timeZoneIdentifier: timeZoneIdentifier
        )
        let startOfNow = calendar.startOfDay(for: .now)
        let startOfDate = calendar.startOfDay(for: date)
        let dayDiff = calendar.dateComponents([.day], from: startOfNow, to: startOfDate).day
        switch dayDiff {
        case 0: return "Today \(clockAndZone)"
        case 1: return "Tomorrow \(clockAndZone)"
        case -1: return "Yesterday \(clockAndZone)"
        case let delta? where (2..<6).contains(delta):
            var style = Date.FormatStyle.dateTime.weekday(.wide)
            style.timeZone = resolved.timeZone
            return "\(date.formatted(style)) \(clockAndZone)"
        default:
            var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
            style.timeZone = resolved.timeZone
            return "\(date.formatted(style)), \(clockAndZone)"
        }
    }

    /// "41 s", "2 min 5 s", "1 hr 3 min".
    static func duration(_ seconds: TimeInterval) -> String {
        Duration.seconds(max(0, seconds.rounded()))
            .formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
    }

    /// Where results go: "Kept on the gateway", "Telegram · chat 481920", "Bot Chat".
    static func delivery(_ deliver: String?) -> String {
        RoutineDeliveryTarget.parse(deliver).displayLabel
    }
}
