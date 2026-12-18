import Foundation
import HermesKit
import Observation
import SwiftUI

/// Hermes' scheduled jobs, shown as Tasks (`docs/tasks.md`). A change shows at once and settles in
/// place when the gateway answers (`docs/chat.md` §4a): New Task's row appears as the sheet closes,
/// Pause and Delete move the row now, and a refusal puts it back with a note.
@MainActor
@Observable
final class TasksModel {
    /// What the gateway last said.
    private var gatewayJobs: [CronJob] = []
    private var pending = PendingChanges<CronJob>()
    /// Tasks whose Run Now hasn't shown its run yet: the gateway hasn't answered, or its
    /// scheduler hasn't started the run (`docs/tasks.md` §1).
    private(set) var starting: Set<String> = []
    /// Run Now the gateway took, each with the task as it was then, until a read shows the run or
    /// `runWait` has passed.
    private var askedRuns: [String: (before: CronJob, until: Date)] = [:]
    /// Hermes's scheduler ticks every 60 s, so a run asked for shows within about that.
    static let runWait: TimeInterval = 75
    /// New tasks the gateway made: the row's id while it was on its way, and the gateway's id, so
    /// a detail opened on the new row keeps working.
    private var madeIDs: [String: String] = [:]
    private(set) var isLoading = false
    @ObservationIgnored private let jobsRead = LatestRead<[CronJob]>()
    /// Why the last read failed, as it came: the card words it (`docs/errors.md` §14.4 `task.load`).
    private(set) var loadFailure: (any Error)?
    /// What the gateway refused, said once.
    var refusal: RefusedChange?
    /// Who an error came from, so a refusal names the gateway (`docs/errors.md` §14.4 `task.change`).
    @ObservationIgnored var problemContext: (any Error) -> Problem.Context = { _ in Problem.Context() }
    /// A new task the gateway refused, kept so New Task can open with it again.
    var refusedDraft: TaskPrefill?
    /// Newest raw run per task (before `ScheduledRuns.shown` filters empty runs), so Wave 2D
    /// diagnosis can show execution duration, saved output summary, and clean silent runs.
    private(set) var latestRuns: [String: CronRun] = [:]
    /// Per-task `RoutineRefusal` (e.g. `control_socket_no_answer`), never retried automatically.
    private(set) var taskRefusals: [String: RoutineRefusal] = [:]

    /// The tasks with every change still on its way: active first by next run, paused last.
    var jobs: [CronJob] {
        pending.applied(to: gatewayJobs).sorted(by: Self.order)
    }

    /// Splits an optional `[bot:<profile>]` prefix from a cron job name.
    static func parseBotTag(name: String) -> (bot: String?, title: String) {
        guard let range = name.range(
            of: #"^\[bot:([a-z0-9][a-z0-9_-]*)\]\s*"#,
            options: [.regularExpression, .caseInsensitive]
        ) else {
            return (nil, name.isEmpty ? "Untitled routine" : name)
        }
        let tag = name[range]
        let bot = tag.dropFirst(5).prefix { $0 != "]" }.lowercased()
        let title = String(name[range.upperBound...])
        return (bot, title.isEmpty ? "Untitled routine" : title)
    }

    /// Wave 2D diagnosis for a job within a workspace, resolving the running profile and owner name.
    func diagnosis(for job: CronJob, in workspace: BotWorkspace, now: Date = .now) -> RoutineDeliveryDiagnosis {
        let profile = workspace.bot.profileName ?? "default"
        let (taggedBot, _) = Self.parseBotTag(name: job.name)
        let target = RoutineDeliveryTarget.parse(job.deliver)
        let ownerProfile = taggedBot ?? target.targetProfile ?? profile
        let ownerName = workspace.roster?.bot(named: ownerProfile)?.title
        return diagnosis(
            for: job,
            runningProfile: profile,
            ownerDisplayName: ownerName,
            now: now
        )
    }

    /// Wave 2D diagnosis separating execution from delivery, with explicit IANA timezone and
    /// sanitized unsent repair draft (`docs/tasks.md` §1, §6).
    func diagnosis(
        for job: CronJob,
        runningProfile: String = "default",
        expectedProfile: String? = nil,
        ownerDisplayName: String? = nil,
        now: Date = .now
    ) -> RoutineDeliveryDiagnosis {
        RoutineDeliveryDiagnosis.diagnose(
            job: job,
            lastRun: latestRuns[job.id],
            runningProfile: runningProfile,
            expectedProfile: expectedProfile,
            ownerDisplayName: ownerDisplayName,
            refusal: taskRefusals[job.id],
            now: now
        )
    }

    /// Records the newest raw run for a task so list and detail stay in sync without showing empty
    /// runs in Recent runs.
    func recordLatestRun(_ run: CronRun?, for jobID: String) {
        if let run {
            latestRuns[jobID] = run
            if taskRefusals[jobID]?.isRetryUncertain == true {
                taskRefusals[jobID] = nil
            }
        } else {
            latestRuns[jobID] = nil
        }
    }

    /// Loads the newest raw run for each active task that has run, when Bot Mode is connected, so
    /// list rows distinguish clean silent runs (`Ran · No output`) and delivery-failed durations.
    func loadLatestRuns(roster: BotRoster?, profile: String?) async {
        guard let roster, roster.isConnected else { return }
        let candidates = jobs.filter { !isAdding($0) && $0.lastRunAt != nil }
        for job in candidates.prefix(20) {
            guard !Task.isCancelled else { return }
            if let cached = latestRuns[job.id], let lastAt = job.lastRunAt,
               let startedAt = cached.startedAt, abs(startedAt.timeIntervalSince(lastAt)) < 120 {
                continue
            }
            if let fetched = try? await roster.cronRuns(jobID: job.id, profile: profile, limit: 1) {
                recordLatestRun(fetched.first, for: job.id)
            }
        }
    }

    /// Records a refusal for a task (such as `control_socket_no_answer`), never retrying it.
    func recordRefusal(_ refusal: RoutineRefusal, for jobID: String) {
        taskRefusals[jobID] = refusal
    }

    /// Clears a recorded refusal once the person has checked Past runs or a new run started.
    func clearRefusal(for jobID: String) {
        taskRefusals[jobID] = nil
    }

    /// Opens the routine's chat or Bot composer with the sanitized text as an unsent draft,
    /// focused for review. Never auto-sends diagnostics and never auto-reruns the job.
    func stageRepairDraft(_ draft: RoutineRepairDraft, in workspace: BotWorkspace) {
        if let profile = draft.targetProfile,
           let roster = workspace.roster,
           roster.isConnected,
           roster.bot(named: profile) != nil {
            let conversation = roster.conversation(for: profile)
            conversation.draft = draft.body
            workspace.sidebarMode = .bots
            workspace.pick(.bot(profile))
            workspace.composerFocusRequest = conversation.id
        } else {
            workspace.sidebarMode = .chats
            workspace.startNewChat()
            if let conversation = workspace.draft {
                conversation.draft = draft.body
                workspace.composerFocusRequest = conversation.id
            }
        }
        AccessibilityNotification.Announcement(String(localized: "Repair draft staged in chat. Review before sending.")).post()
    }

    /// The task with this id, following a new task to the id the gateway gave it.
    func job(id: String) -> CronJob? {
        let id = madeIDs[id] ?? id
        return jobs.first { $0.id == id }
    }

    /// A new task the gateway hasn't made yet: it can't be paused, run or deleted until it has.
    func isAdding(_ job: CronJob) -> Bool {
        job.id.hasPrefix(Self.newPrefix) && pending.isPending(job.id)
    }

    /// Reads the list. A read cancels the one still on its way, so the newest answer stands.
    func load(client: HermesClient?) async {
        guard let client else { return }
        isLoading = true
        guard let result = await jobsRead.read({ try await client.jobs() }) else {
            // Replaced by a newer read, or Tasks closed: what's shown stays.
            isLoading = jobsRead.isReading
            return
        }
        isLoading = false
        switch result {
        case .success(let jobs):
            gatewayJobs = jobs
            loadFailure = nil
            let liveIDs = Set(jobs.map(\.id))
            latestRuns = latestRuns.filter { liveIDs.contains($0.key) }
            for job in jobs where job.isRunning {
                taskRefusals[job.id] = nil
            }
        case .failure(let error):
            loadFailure = error
        }
        settleAskedRuns()
    }

    /// New Task: the row shows now, and the gateway's job replaces it.
    func create(_ draft: NewCronJob, client: HermesClient?) async {
        guard let client else {
            // New Task has closed: keep what was typed.
            refusedDraft = TaskPrefill(name: draft.name, schedule: draft.schedule, prompt: draft.prompt)
            refusal = RefusedChange(String(localized: "Couldn't add “\(draft.name)”"),
                                    message: String(localized: "The gateway isn't connected. Edit it and try again."))
            return
        }
        let id = Self.newPrefix + UUID().uuidString
        let token = pending.begin(.insert(CronJob(making: draft, id: id)), for: id)
        do {
            let created = try await client.createJob(draft)
            gatewayJobs.removeAll { $0.id == created.id }
            gatewayJobs.append(created)
            madeIDs[id] = created.id
        } catch {
            refusedDraft = TaskPrefill(name: draft.name, schedule: draft.schedule, prompt: draft.prompt)
            refusal = RefusedChange(String(localized: "Couldn't add “\(draft.name)”"), message: Problem.changeCause(error, in: problemContext(error))
                + " " + String(localized: "Edit it and try again."))
        }
        pending.settle(token, for: id)
    }

    func setPaused(_ job: CronJob, _ paused: Bool, client: HermesClient?) async {
        guard let client, !isAdding(job) else { return }
        let token = pending.begin(.update(job.paused(paused)), for: job.id)
        do {
            let updated = paused ? try await client.pauseJob(id: job.id) : try await client.resumeJob(id: job.id)
            take(updated)
        } catch {
            if pending.isNewest(token, for: job.id) {
                refusal = RefusedChange(paused ? String(localized: "Couldn't pause “\(job.name)”") : String(localized: "Couldn't resume “\(job.name)”"), error: error, in: problemContext(error))
            }
        }
        pending.settle(token, for: job.id)
    }

    /// How often Tasks reads the list again: every 5 s while a Run Now waits for its run, every
    /// 10 s while a run is going on, so "Running now" ends when the run does; otherwise never.
    var refreshInterval: Duration? {
        if !askedRuns.isEmpty { return .seconds(5) }
        return jobs.contains(where: \.isRunning) ? .seconds(10) : nil
    }

    /// Run Now: the row says it's starting until the list shows the run. Hermes only marks the
    /// task due, and its scheduler starts the run at its next tick (`docs/tasks.md` §1), so Tasks
    /// reads the list until the run shows (`refreshInterval`) or `runWait` has passed.
    func runNow(_ job: CronJob, client: HermesClient?) async {
        guard let client, !isAdding(job), !starting.contains(job.id) else { return }
        let before = gatewayJobs.first { $0.id == job.id } ?? job
        starting.insert(job.id)
        do {
            try await client.runJobNow(id: job.id)
            AccessibilityNotification.Announcement(String(localized: "\(job.name) started")).post()
            askedRuns[job.id] = (before, Date.now.addingTimeInterval(Self.runWait))
            await load(client: client)
        } catch {
            starting.remove(job.id)
            if let routineRefusal = RoutineRefusal.runNow(error), routineRefusal.isRetryUncertain {
                taskRefusals[job.id] = routineRefusal
            }
            refusal = RefusedChange(String(localized: "Couldn't run “\(job.name)”"), error: error, in: problemContext(error), undone: false)
        }
    }

    /// Ends "Starting…" for each Run Now whose run the list now shows, or that has waited long
    /// enough. A task that's gone (a one-shot that ran) has nothing left to show.
    private func settleAskedRuns() {
        let now = Date.now
        for (id, asked) in askedRuns {
            let shown = gatewayJobs.first { $0.id == id }.map { $0.showsRun(askedOf: asked.before) } ?? true
            if shown || now >= asked.until {
                askedRuns[id] = nil
                starting.remove(id)
            }
        }
    }

    /// Delete, once Tasks has asked: the row goes now, and comes back if the gateway refuses (§1).
    func remove(_ job: CronJob, client: HermesClient?) async {
        guard let client, !isAdding(job) else { return }
        let token = pending.begin(.remove, for: job.id)
        do {
            try await client.deleteJob(id: job.id)
            gatewayJobs.removeAll { $0.id == job.id }
            latestRuns[job.id] = nil
            taskRefusals[job.id] = nil
        } catch {
            if pending.isNewest(token, for: job.id) {
                refusal = RefusedChange(String(localized: "Couldn't delete “\(job.name)”"), error: error, in: problemContext(error))
            }
        }
        pending.settle(token, for: job.id)
    }

    private func take(_ job: CronJob) {
        if let index = gatewayJobs.firstIndex(where: { $0.id == job.id }) {
            gatewayJobs[index] = job
        }
    }

    private static let newPrefix = "new-task-"

    private static func order(_ lhs: CronJob, _ rhs: CronJob) -> Bool {
        switch (lhs.isPaused, rhs.isPaused) {
        case (false, true): return true
        case (true, false): return false
        default: return (lhs.nextRunAt ?? .distantFuture) < (rhs.nextRunAt ?? .distantFuture)
        }
    }
}
