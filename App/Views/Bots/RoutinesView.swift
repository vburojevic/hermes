import HermesKit
import SwiftUI

/// A Bot's routines: scheduled prompts whose results land in its Bot Chat.
struct RoutinesView: View {
    let roster: BotRoster
    let botName: String
    /// A routine to show first, by its title: a chat's delivery opened here (`docs/chat.md` §2a).
    var focus: String?
    /// The gateway's own profile (nil for the main one): Past runs opens only its runs as chats.
    var gatewayProfile: String?
    /// Opens a past run as a chat, titled after its routine (`docs/tasks.md` §5).
    var openRun: ((CronRun, String) -> Void)?
    let onDone: () -> Void

    @State private var model: RoutinesModel
    @State private var isAdding = false
    /// What New Routine opens with: a routine the gateway refused, to edit and try again.
    @State private var draft: RoutineDraft?
    @State private var removing: BotRoutine?
    @State private var inspecting: BotRoutine?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var app: AppModel?
    @Environment(WindowRouter.self) private var router: WindowRouter?

    init(roster: BotRoster, botName: String, focus: String? = nil, gatewayProfile: String? = nil,
         openRun: ((CronRun, String) -> Void)? = nil, onDone: @escaping () -> Void) {
        self.roster = roster
        self.botName = botName
        self.focus = focus
        self.gatewayProfile = gatewayProfile
        self.openRun = openRun
        self.onDone = onDone
        _model = State(initialValue: RoutinesModel(roster: roster, botName: botName))
    }

    private var routines: [BotRoutine] { model.routines }

    private var bot: BotProfile? { roster.bot(named: botName) }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Routines")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        // A view-only sheet: the system's close button.
                        Button(role: .close, action: onDone)
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            isAdding = true
                        } label: {
                            Label("New Routine", systemImage: "plus")
                        }
                        .disabled(!roster.isConnected)
                    }
                }
                .navigationDestination(isPresented: $isAdding) {
                    // Save comes straight back here: the routine shows in the list and settles there.
                    NewRoutineView(roster: roster, botName: botName, draft: draft ?? RoutineDraft()) { saved in
                        isAdding = false
                        draft = nil
                        Task { await model.add(saved) }
                    }
                }
                .navigationDestination(item: $inspecting) { routine in
                    RoutineDetailView(
                        routine: routine,
                        model: model,
                        roster: roster,
                        botName: botName,
                        gatewayProfile: gatewayProfile,
                        workspace: app?.workspaces[roster.botID],
                        openRun: openRun,
                        onRemove: { target in
                            inspecting = nil
                            removing = target
                        },
                        onStageDraft: { repairDraft in
                            model.stageRepairDraft(repairDraft, in: app?.workspaces[roster.botID])
                            onDone()
                        }
                    )
                }
        }
        .task { await model.load() }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        #endif
        .alert(model.refusal?.title ?? "", isPresented: refusalBinding, presenting: model.refusal) { _ in
            if let refused = model.refusedDraft {
                Button("Edit Routine") {
                    model.refusedDraft = nil
                    draft = refused
                    isAdding = true
                }
                Button("Discard", role: .cancel) { model.refusedDraft = nil }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { refusal in
            Text(refusal.message)
        }
        .confirmationDialog("Delete this routine?", isPresented: removeBinding, titleVisibility: .visible, presenting: removing) { routine in
            Button("Delete", role: .destructive) {
                Task { await model.remove(routine) }
            }
        } message: { routine in
            Text("“\(routine.title)” stops running. Its past results stay in the chat.")
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading where routines.isEmpty:
            SkeletonRows()
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        case .failed(let problem, let context) where routines.isEmpty:
            ScrollView {
                HeldProblemCard(problem: problem, context: context, size: .screen) { action in
                    if action.readsAgain {
                        Task { await model.load() }
                    } else if action.editsGateway, let bot = app?.workspaces[roster.botID]?.bot {
                        router?.sheet = .editGateway(bot)
                    }
                }
                .frame(maxWidth: 520)
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("routines.loadProblem")
        default:
            #if os(macOS)
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                list
            }
            #else
            list
            #endif
        }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            List {
                #if os(iOS)
                Section {
                    header
                }
                .listRowBackground(Color.clear)
                #endif
                if routines.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "alarm")
                                .font(.title.weight(.light))
                                .foregroundStyle(Theme.tertiaryText)
                                .symbolEffect(.wiggle, options: .repeat(.periodic(3, delay: 2.5)), isActive: !reduceMotion)
                                .accessibilityHidden(true)
                            Text("No routines yet")
                                .font(.headline)
                            Text("A morning briefing, a weekly report, a reminder in an hour: \(bot?.title ?? botName) runs it on schedule and posts the result here.")
                                .font(.footnote)
                                .foregroundStyle(Theme.secondaryText)
                                .multilineTextAlignment(.center)
                            Button("New Routine", systemImage: "plus") { isAdding = true }
                                .prominentGlassButton()
                                .padding(.top, 4)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                    }
                } else {
                    Section {
                        ForEach(routines) { routine in
                            let adding = model.isAdding(routine)
                            let diagnosis = model.diagnosis(for: routine)
                            RoutineRow(
                                routine: routine,
                                diagnosis: diagnosis,
                                isAdding: adding,
                                isStarting: model.starting.contains(routine.id),
                                onInspect: adding ? nil : { inspecting = routine }
                            ) { paused in
                                Task { await model.setPaused(routine, paused) }
                            }
                            .id(routine.id)
                            .listRowBackground(isFocused(routine) ? Theme.infoTint : nil)
                            .accessibilityAddTraits(isFocused(routine) ? .isSelected : [])
                            .contextMenu {
                                if !adding { actions(for: routine, diagnosis: diagnosis) }
                            }
                            .swipeActions(edge: .trailing) {
                                if !adding {
                                    Button(role: .destructive) {
                                        removing = routine
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                    Button {
                                        Task { await model.runNow(routine) }
                                    } label: {
                                        Label("Run Now", systemImage: "play")
                                    }
                                    .tint(Theme.success)
                                }
                            }
                        }
                    }
                    Section {
                        NavigationLink {
                            RoutineRunsView(roster: roster, botName: botName, routines: routines.filter { !model.isAdding($0) },
                                            gatewayProfile: gatewayProfile, open: openRun)
                        } label: {
                            Label("Past runs", systemImage: "clock.arrow.circlepath")
                        }
                    }
                }
            }
            #if os(macOS)
            .listStyle(.inset)
            #else
            .listStyle(.insetGrouped)
            #endif
            .refreshable { await model.load() }
            .onChange(of: routines.first(where: isFocused)?.id, initial: true) { _, id in
                guard let id else { return }
                withAnimation(reduceMotion ? nil : .smooth) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    /// The routine a delivery named; a Bot's routines are told apart by title.
    private func isFocused(_ routine: BotRoutine) -> Bool {
        focus.map { routine.title.caseInsensitiveCompare($0) == .orderedSame } ?? false
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let bot {
                BotFace(appearance: roster.appearance(for: bot), size: 40)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(bot?.title ?? botName)
                    .font(.headline)
                Text("Routines run on a schedule, even when this device is asleep.")
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func actions(for routine: BotRoutine, diagnosis: RoutineDeliveryDiagnosis) -> some View {
        Button("Details", systemImage: "info.circle") {
            inspecting = routine
        }
        if diagnosis.canDraftRepair, let repairDraft = diagnosis.repairDraft {
            Button("Stage Repair Draft in Chat", systemImage: "pencil.line") {
                model.stageRepairDraft(repairDraft, in: app?.workspaces[roster.botID])
                onDone()
            }
        }
        Divider()
        Button("Run Now", systemImage: "play") {
            Task { await model.runNow(routine) }
        }
        Button(routine.isPaused ? "Resume" : "Pause", systemImage: routine.isPaused ? "play.circle" : "pause.circle") {
            Task { await model.setPaused(routine, !routine.isPaused) }
        }
        Divider()
        Button("Delete…", systemImage: "trash", role: .destructive) {
            removing = routine
        }
    }

    private var refusalBinding: Binding<Bool> {
        Binding(get: { model.refusal != nil }, set: { if !$0 { model.refusal = nil } })
    }

    private var removeBinding: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }
}

private struct RoutineRow: View {
    let routine: BotRoutine
    let diagnosis: RoutineDeliveryDiagnosis
    /// New Routine's row before the gateway has made the routine.
    let isAdding: Bool
    /// Run Now before the gateway has the run.
    let isStarting: Bool
    let onInspect: (() -> Void)?
    let setPaused: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let onInspect {
                    Button(action: onInspect) {
                        rowContent
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(Text("Opens routine details and delivery status"))
                } else {
                    rowContent
                }
            }
            Spacer(minLength: 8)
            Toggle("Enabled", isOn: Binding(get: { !routine.isPaused }, set: { setPaused(!$0) }))
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(Theme.success)
                .disabled(isAdding)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private var rowContent: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(routine.title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(routine.isPaused ? Theme.secondaryText : Theme.primaryText)
            Label(diagnosis.listScheduleLine, systemImage: "clock")
                .labelStyle(TightLabelStyle())
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .monospacedDigit()
            if !routine.promptPreview.isEmpty {
                Text(routine.promptPreview)
                    .font(.caption)
                    .foregroundStyle(Theme.tertiaryText)
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                statusBadge
                if routine.deliversToBotChat {
                    Label("Posts here", systemImage: "bubble.left")
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .labelStyle(TightLabelStyle())
            .font(.caption2)
            if let summary = statusSummary {
                Text(summary)
                    .font(.caption2)
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var statusBadge: some View {
        // Still words, not a spinner: the change is shown, the gateway settles it.
        if isAdding {
            Label("Adding…", systemImage: "arrow.up.circle")
                .foregroundStyle(Theme.tertiaryText)
        } else if isStarting {
            Label("Starting…", systemImage: "play.circle")
                .foregroundStyle(Theme.tertiaryText)
        } else if case .running(let since) = diagnosis.kind {
            TimelineView(.periodic(from: since, by: 1)) { context in
                ShimmerText(text: String(localized: "Running now · \(TaskTimes.duration(context.date.timeIntervalSince(since)))"),
                            font: .caption2, tone: .row)
            }
        } else {
            switch diagnosis.kind {
            case .running:
                EmptyView()
            case .deliveryFailed:
                RoutineStatusBadge(title: String(localized: "Delivery failed"), symbol: "exclamationmark.triangle.fill", kind: .warning)
            case .didNotStart:
                RoutineStatusBadge(title: String(localized: "Didn't start"), symbol: "exclamationmark.circle.fill", kind: .danger)
            case .executionFailed:
                RoutineStatusBadge(title: String(localized: "Last run failed"), symbol: "exclamationmark.circle.fill", kind: .danger)
            case .retryUncertain:
                RoutineStatusBadge(title: String(localized: "May still start"), symbol: "clock.badge.exclamationmark", kind: .caution)
            case .wrongProfile:
                RoutineStatusBadge(title: String(localized: "Wrong profile"), symbol: "exclamationmark.triangle.fill", kind: .caution)
            case .ranWithoutOutput:
                RoutineStatusBadge(title: String(localized: "Ran · No output"), symbol: "checkmark", kind: .success)
            case .paused:
                Label("Paused", systemImage: "pause.fill")
                    .foregroundStyle(Theme.warning)
            case .scheduled:
                if let next = diagnosis.nextRunLabel {
                    Text("Next · \(next)")
                        .foregroundStyle(Theme.tertiaryText)
                        .monospacedDigit()
                }
            }
        }
    }

    private var statusSummary: String? {
        switch diagnosis.kind {
        case .deliveryFailed:
            return "\(diagnosis.execution.headline) · \(diagnosis.delivery.detail ?? String(localized: "Results didn't arrive."))"
        case .didNotStart, .executionFailed, .wrongProfile, .retryUncertain:
            return diagnosis.detail
        default:
            return nil
        }
    }
}

/// Routine detail view inside the Bot's Routines sheet (`docs/tasks.md` §5, §6), sharing the exact
/// Wave 2D cards (`RoutineScheduleTimezoneCard`, `RoutineDeliveryRepairCard`,
/// `RoutineStatusTaxonomyRow`, `RoutineRepairDraftSheet`, `RoutineDeliverySettingSheet`).
private struct RoutineDetailView: View {
    let routine: BotRoutine
    let model: RoutinesModel
    let roster: BotRoster
    let botName: String
    let gatewayProfile: String?
    let workspace: BotWorkspace?
    let openRun: ((CronRun, String) -> Void)?
    let onRemove: (BotRoutine) -> Void
    let onStageDraft: (RoutineRepairDraft) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    private enum SheetFollowUp {
        case showSheet(RoutineDetailSheet)
        case stageDraft(RoutineRepairDraft)
    }

    @State private var latestRun: CronRun?
    @State private var inlineReply: String?
    @State private var savedRunExpanded = false
    @State private var activeSheet: RoutineDetailSheet?
    @State private var pendingSheetFollowUp: SheetFollowUp?

    private var current: BotRoutine {
        model.routines.first { $0.id == routine.id } ?? routine
    }

    private var diagnosis: RoutineDeliveryDiagnosis {
        model.diagnosis(for: current)
    }

    private var savedRun: CronRun? {
        let candidate = latestRun ?? model.latestRuns[current.id]
        guard let candidate, !candidate.isLive, !candidate.ranWithoutOutput else { return nil }
        return candidate
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: typeSize.isAccessibilitySize ? 16 : 14) {
                header
                if typeSize.isAccessibilitySize {
                    diagnosisCards
                    savedRunCard
                    RoutineScheduleTimezoneCard(diagnosis: diagnosis)
                } else {
                    RoutineScheduleTimezoneCard(diagnosis: diagnosis)
                    diagnosisCards
                    savedRunCard
                }
                if !current.promptPreview.isEmpty {
                    promptCard
                }
                actionBar
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Theme.groupedBackground)
        .navigationTitle(current.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task(id: current.id) { await loadSavedRun() }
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
                    title: current.title,
                    diagnosis: diagnosis,
                    runningProfile: botName,
                    workspace: workspace,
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

    private func handleSheetDismiss() {
        guard let next = pendingSheetFollowUp else { return }
        pendingSheetFollowUp = nil
        switch next {
        case .showSheet(let sheet):
            activeSheet = sheet
        case .stageDraft(let draft):
            onStageDraft(draft)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(current.title)
                .font(typeSize.isAccessibilitySize ? .title2.weight(.bold) : .title2.weight(.bold))
                .foregroundStyle(Theme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if typeSize.isAccessibilitySize, let compactNext = diagnosis.nextRunCompactAX5 {
                Text(compactNext)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var diagnosisCards: some View {
        switch diagnosis.kind {
        case .deliveryFailed:
            RoutineDeliveryRepairCard(
                diagnosis: diagnosis,
                onReviewDelivery: { activeSheet = .delivery },
                onDraftRepair: { activeSheet = .draft },
                onReadSavedRun: savedRun == nil ? nil : {
                    withAnimation(reduceMotion ? nil : Theme.snappy) {
                        savedRunExpanded.toggle()
                    }
                }
            )
        case .didNotStart, .executionFailed, .wrongProfile, .retryUncertain, .ranWithoutOutput:
            RoutineStatusTaxonomyRow(
                diagnosis: diagnosis,
                onPrimaryAction: diagnosis.kind == .wrongProfile ? { activeSheet = .draft } : nil
            )
            if diagnosis.kind == .didNotStart || diagnosis.kind == .executionFailed, diagnosis.repairDraft != nil {
                Button("Draft Repair", systemImage: "pencil.line") {
                    activeSheet = .draft
                }
                .cardButton()
                .controlSize(.small)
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

    @ViewBuilder
    private var savedRunCard: some View {
        if diagnosis.kind == .deliveryFailed, let savedRun {
            let displayRun: CronRun = {
                var copy = savedRun
                if let inlineReply { copy.summary = inlineReply }
                return copy
            }()
            let canOpenAsChat = openRun != nil && savedRun.opensAsChat(gatewayProfile: gatewayProfile)
            RoutineSavedOutputCard(
                run: displayRun,
                timeZoneIdentifier: current.timezone,
                isExpanded: savedRunExpanded,
                onToggleExpand: {
                    withAnimation(reduceMotion ? nil : Theme.snappy) {
                        savedRunExpanded.toggle()
                    }
                },
                onOpenChat: canOpenAsChat ? { openRun?(savedRun, current.title) } : nil
            )
        }
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Prompt")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityAddTraits(.isHeader)
            Text(current.promptPreview)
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

    @ViewBuilder
    private var actionBar: some View {
        let isStarting = model.starting.contains(current.id)
        let pauseTitle = current.isPaused ? String(localized: "Resume") : String(localized: "Pause")
        let runTitle = isStarting ? String(localized: "Starting…") : String(localized: "Run Now")
        if typeSize.isAccessibilitySize {
            VStack(spacing: 10) {
                RoutineStackedActionButton(title: runTitle, prominent: true) {
                    Task { await model.runNow(current) }
                }
                .disabled(isStarting)
                RoutineStackedActionButton(title: pauseTitle, prominent: false) {
                    Task { await model.setPaused(current, !current.isPaused) }
                }
                Button(role: .destructive) {
                    onRemove(current)
                } label: {
                    Text("Delete Routine")
                        .font(.headline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .cardButton()
            }
        } else {
            HStack(spacing: 8) {
                Button(pauseTitle, systemImage: current.isPaused ? "play" : "pause") {
                    Task { await model.setPaused(current, !current.isPaused) }
                }
                .cardButton()
                .frame(maxWidth: .infinity)

                Button(runTitle, systemImage: "play.fill") {
                    Task { await model.runNow(current) }
                }
                .inkFilledButton()
                .disabled(isStarting)
                .frame(maxWidth: .infinity)

                Button(role: .destructive) {
                    onRemove(current)
                } label: {
                    Image(systemName: "trash")
                }
                .cardButton()
                .accessibilityLabel("Delete routine")
            }
        }
    }

    private func loadSavedRun() async {
        guard roster.isConnected else { return }
        if let fetched = try? await roster.cronRuns(jobID: current.id, profile: botName, limit: 10) {
            model.recordLatestRun(fetched.first, for: current.id)
            latestRun = fetched.first
            if let run = fetched.first, let sessionID = run.sessionID, !run.ranWithoutOutput {
                let profile = run.profile ?? botName
                if let transcript = try? await roster.transcript(storedSessionID: sessionID, profile: profile, limit: 20),
                   let reply = ScheduledRuns.reply(in: transcript) {
                    inlineReply = reply
                }
            }
        }
    }
}

/// Builds a routine: what to do, and when.
/// Save comes straight back to the list, where the routine settles (`docs/tasks.md` §5).
struct NewRoutineView: View {
    let roster: BotRoster
    let botName: String
    let onSave: (RoutineDraft) -> Void

    @State private var title: String
    @State private var prompt: String
    @State private var kind: RoutineSchedule.Kind
    @State private var time: Date
    @State private var weekday: Int
    @State private var hours: Int
    @State private var delay: RoutineSchedule.Delay
    @State private var cron: String
    @State private var postsInChat: Bool

    init(roster: BotRoster, botName: String, draft: RoutineDraft, onSave: @escaping (RoutineDraft) -> Void) {
        self.roster = roster
        self.botName = botName
        self.onSave = onSave
        _title = State(initialValue: draft.title)
        _prompt = State(initialValue: draft.prompt)
        _kind = State(initialValue: draft.schedule.kind)
        _time = State(initialValue: draft.schedule.time)
        _weekday = State(initialValue: draft.schedule.weekday)
        _hours = State(initialValue: draft.schedule.hours)
        _delay = State(initialValue: draft.schedule.delay)
        _cron = State(initialValue: draft.schedule.cron)
        _postsInChat = State(initialValue: draft.postsInChat)
    }

    private var routineSchedule: RoutineSchedule {
        RoutineSchedule(kind: kind, time: time, weekday: weekday, hours: hours, delay: delay, cron: cron)
    }

    private var schedule: String { routineSchedule.expression }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespaces).isEmpty
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !schedule.isEmpty
    }

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $title, prompt: Text("Morning briefing"))
                TextField("What should it do?", text: $prompt, prompt: Text("Summarise the news and my calendar for today."), axis: .vertical)
                    .lineLimit(3...8)
            } footer: {
                Text("\(roster.bot(named: botName)?.title ?? botName) gets this as a message each time the routine runs.")
            }

            Section("When") {
                Picker("Repeats", selection: $kind) {
                    ForEach(RoutineSchedule.Kind.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                switch kind {
                case .daily, .weekdays:
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                case .weekly:
                    Picker("Day", selection: $weekday) {
                        ForEach(1...7, id: \.self) { day in
                            Text(Calendar.current.weekdaySymbols[day - 1]).tag(day)
                        }
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                case .hourly:
                    Stepper(hours == 1 ? String(localized: "Every hour") : String(localized: "Every \(hours) hours"), value: $hours, in: 1...24)
                case .once:
                    Picker("In", selection: $delay) {
                        ForEach(RoutineSchedule.Delay.allCases) { delay in
                            Text(delay.label).tag(delay)
                        }
                    }
                case .custom:
                    TextField("Cron expression", text: $cron, prompt: Text("0 8 * * *"))
                        .font(Theme.Typography.code)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
            }

            Section {
                Toggle("Post results in the Bot Chat", isOn: $postsInChat)
            } footer: {
                Text(RoutineSchedule.describe(schedule))
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Routine")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!canSave)
            }
        }
    }

    private func save() {
        guard canSave else { return }
        onSave(RoutineDraft(title: title, prompt: prompt, schedule: routineSchedule, postsInChat: postsInChat))
    }
}

/// Hermes schedules: cron expressions, `every 6h`, and one-shots like `in 30m`
/// (a bare `30m` would repeat).
struct RoutineSchedule: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case daily, weekdays, weekly, hourly, once, custom
        var id: String { rawValue }

        var label: String {
            switch self {
            case .daily: String(localized: "Every day")
            case .weekdays: String(localized: "Weekdays")
            case .weekly: String(localized: "Every week")
            case .hourly: String(localized: "Every few hours")
            case .once: String(localized: "Once")
            case .custom: String(localized: "Custom (cron)")
            }
        }
    }

    enum Delay: String, CaseIterable, Identifiable {
        case fifteenMinutes = "15m", thirtyMinutes = "30m", oneHour = "1h", threeHours = "3h", tomorrow = "24h"
        var id: String { rawValue }

        var label: String {
            switch self {
            case .fifteenMinutes: String(localized: "15 minutes")
            case .thirtyMinutes: String(localized: "30 minutes")
            case .oneHour: String(localized: "1 hour")
            case .threeHours: String(localized: "3 hours")
            case .tomorrow: String(localized: "24 hours")
            }
        }
    }

    var kind: Kind
    var time: Date
    var weekday: Int
    var hours: Int
    var delay: Delay
    var cron: String

    var expression: String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let minute = parts.minute ?? 0, hour = parts.hour ?? 8
        switch kind {
        case .daily: return "\(minute) \(hour) * * *"
        case .weekdays: return "\(minute) \(hour) * * 1-5"
        case .weekly: return "\(minute) \(hour) * * \(weekday - 1)"
        case .hourly: return "every \(hours)h"
        case .once: return "in \(delay.rawValue)"
        case .custom: return cron.trimmingCharacters(in: .whitespaces)
        }
    }

    /// A readable line for a stored schedule; unknown forms are shown as they are.
    static func describe(_ schedule: String) -> String {
        let text = schedule.trimmingCharacters(in: .whitespaces)
        let lower = text.lowercased()
        if lower.hasPrefix("once") || lower.hasPrefix("in ") {
            let rest = lower.replacingOccurrences(of: "once", with: "").replacingOccurrences(of: "in ", with: "").trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? String(localized: "Once") : String(localized: "Once, in \(humanDuration(rest))")
        }
        if lower.hasPrefix("every ") {
            return String(localized: "Every \(humanDuration(String(lower.dropFirst(6))))")
        }
        let fields = text.split(separator: " ").map(String.init)
        guard fields.count == 5, let minute = Int(fields[0]), let hour = Int(fields[1]), fields[2] == "*", fields[3] == "*" else {
            return text
        }
        let clock = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: .now)?
            .formatted(date: .omitted, time: .shortened) ?? "\(hour):\(minute)"
        switch fields[4] {
        case "*": return String(localized: "Every day at \(clock)")
        case "1-5": return String(localized: "Weekdays at \(clock)")
        case "0,6", "6,0": return String(localized: "Weekends at \(clock)")
        default:
            let days = fields[4].split(separator: ",").compactMap { Int($0) }.filter { (0...7).contains($0) }
            guard !days.isEmpty, days.count == fields[4].split(separator: ",").count else { return text }
            let names = days.map { Calendar.current.weekdaySymbols[$0 % 7] }
            return String(localized: "\(names.formatted(.list(type: .and))) at \(clock)")
        }
    }

    /// `90m` → "90 minutes", `6h` → "6 hours", `1d` → "1 day".
    private static func humanDuration(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let unit = trimmed.last, let value = Int(trimmed.dropLast()) else { return trimmed }
        var measurement: Measurement<UnitDuration>
        switch unit {
        case "m": measurement = .init(value: Double(value), unit: .minutes)
        case "h": measurement = .init(value: Double(value), unit: .hours)
        case "d": return value == 1 ? String(localized: "1 day") : String(localized: "\(value) days")
        case "s": measurement = .init(value: Double(value), unit: .seconds)
        default: return trimmed
        }
        if measurement.unit == .minutes, value % 60 == 0, value >= 120 {
            measurement = .init(value: Double(value / 60), unit: .hours)
        }
        return measurement.formatted(.measurement(width: .wide, usage: .asProvided))
    }
}

/// Caption-sized labels: the default icon gap is sized for body text.
private struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon
            configuration.title
        }
    }
}
