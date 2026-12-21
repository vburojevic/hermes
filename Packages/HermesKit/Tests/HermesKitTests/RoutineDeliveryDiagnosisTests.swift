import Foundation
import Testing
@testable import HermesKit

/// Polish Wave 2D routine delivery diagnosis, explicit IANA timezone formatting, status taxonomy,
/// sanitized unsent repair draft builder, and backward-compatible JSON decoding
/// (`docs/tasks.md`, `blocks/polish-routines.elyx`).
@Suite("Routine delivery diagnosis")
struct RoutineDeliveryDiagnosisTests {
    private static let zagreb = TimeZone(identifier: "Europe/Zagreb")!
    private static let newYork = TimeZone(identifier: "America/New_York")!
    private static let tokyo = TimeZone(identifier: "Asia/Tokyo")!
    private static let utc = TimeZone(identifier: "UTC")!

    private static func iso(_ value: String) -> Date {
        HermesDate.fromISO(value)!
    }

    // MARK: - Execution vs Delivery Separation

    @Test func deliveryFailureSeparatesExecutionSuccessFromDeliveryError() {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let ranAt = Self.iso("2026-12-18T07:30:00+01:00")
        let nextRunAt = Self.iso("2026-12-19T07:30:00+01:00")

        let job = CronJob(
            id: "job_papers",
            name: "Morning papers",
            prompt: "Summarize today's top arXiv papers.",
            scheduleDisplay: "every day at 07:30",
            nextRunAt: nextRunAt,
            lastRunAt: ranAt,
            lastStatus: "delivery_failed",
            lastError: nil,
            lastDeliveryError: "telegram:481920 rejected (403 Forbidden: bot removed from chat)",
            deliver: "telegram:481920",
            timezone: "Europe/Zagreb"
        )
        let savedRun = CronRun(
            sessionID: "cron_job_papers_20261218_073000",
            startedAt: ranAt,
            endedAt: ranAt.addingTimeInterval(18),
            summary: "3 papers summarized",
            failed: false,
            messageCount: 2,
            profile: "researcher"
        )

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(
            job: job,
            lastRun: savedRun,
            runningProfile: "researcher",
            ownerDisplayName: "Research Buddy",
            now: now,
            fallbackTimeZone: Self.utc
        )

        #expect(diagnosis.kind == .deliveryFailed)
        #expect(diagnosis.tone == .warning)
        #expect(diagnosis.badgeText == "Delivery failed")
        #expect(diagnosis.isError)
        #expect(!diagnosis.shouldAutoRetry)
        #expect(diagnosis.canReviewDelivery)
        #expect(diagnosis.canDraftRepair)

        // Execution is visibly succeeded with saved output.
        #expect(diagnosis.execution.outcome == .succeeded)
        #expect(diagnosis.execution.outputSavedInPastRuns)
        #expect(diagnosis.execution.headline == "Job ran and finished · 07:30 CET · 18s")
        #expect(diagnosis.execution.detail == "Output saved in Research Buddy's Past runs · Read inline")
        #expect(diagnosis.execution.savedOutputSummary == "3 papers summarized")

        // Delivery is visibly failed with verbatim error.
        #expect(diagnosis.delivery.outcome == .failed)
        #expect(diagnosis.delivery.headline == "Delivery failed · Results didn't arrive")
        #expect(diagnosis.delivery.detail == "The routine completed normally, but Telegram rejected the post.")
        #expect(diagnosis.delivery.rawError == "telegram:481920 rejected (403 Forbidden: bot removed from chat)")
        #expect(diagnosis.deliveryTarget.displayLabel == "Telegram · chat 481920")

        // Explicit timezone next run.
        #expect(diagnosis.nextRunLabel == "Tomorrow 07:30 CET (Europe/Zagreb)")
        #expect(diagnosis.nextRunCompactAX5 == "Next: 07:30 CET (Europe/Zagreb)")
        #expect(diagnosis.listScheduleLine == "Every day 07:30 CET · Telegram")
        #expect(diagnosis.ownerLabel == "Research Buddy (@researcher)")
    }

    @Test func botRoutineDeliveryFailureDoesNotConflateWithExecutionFailure() throws {
        let json = try #require(JSONValue.parse("""
        {
            "job_id": "job_papers",
            "name": "[bot:researcher] Morning papers",
            "schedule": "30 7 * * *",
            "deliver": "telegram:481920",
            "timezone": "Europe/Zagreb",
            "enabled": true,
            "state": "scheduled",
            "next_run_at": "2026-12-19T07:30:00+01:00",
            "last_run_at": "2026-12-18T07:30:00+01:00",
            "last_status": "delivery_failed",
            "last_delivery_error": "telegram:481920 rejected (403 Forbidden: bot removed from chat)",
            "last_error": null
        }
        """))
        let routine = try #require(BotRoutine(json: json))
        #expect(!routine.executionFailed)
        #expect(routine.deliveryFailed)
        #expect(!routine.missedRun)
        #expect(routine.timezone == "Europe/Zagreb")

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(
            routine: routine,
            runningProfile: "researcher",
            ownerDisplayName: "Research Buddy",
            now: Self.iso("2026-12-18T08:00:00+01:00"),
            fallbackTimeZone: Self.utc
        )
        #expect(diagnosis.kind == .deliveryFailed)
        #expect(diagnosis.execution.outcome == .succeeded)
        #expect(diagnosis.delivery.outcome == .failed)
        #expect(diagnosis.profileMismatch == nil)
    }

    // MARK: - Complete Failure & Status Taxonomy

    @Test func lastFireErrorClassifiesAsDidNotStart() {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let fireAt = Self.iso("2026-12-18T02:00:01+01:00")
        let job = CronJob(
            id: "job_index",
            name: "Nightly index build",
            scheduleDisplay: "every day at 02:00",
            nextRunAt: Self.iso("2026-12-19T02:00:00+01:00"),
            lastFireError: "Scheduler offline · Job did not run",
            lastFireErrorAt: fireAt,
            deliver: "local",
            timezone: "Europe/Zagreb"
        )

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(job: job, now: now, fallbackTimeZone: Self.utc)
        #expect(diagnosis.kind == .didNotStart)
        #expect(diagnosis.tone == .danger)
        #expect(diagnosis.badgeText == "Didn't start")
        #expect(diagnosis.isError)
        #expect(diagnosis.headline == "Last run didn't start · 02:00 CET")
        #expect(diagnosis.detail == "last_fire_error: Scheduler offline · Job did not run")
        #expect(diagnosis.execution.outcome == .didNotStart)
        #expect(!diagnosis.execution.outputSavedInPastRuns)
        #expect(diagnosis.delivery.outcome == .notApplicable)
        #expect(diagnosis.listScheduleLine == "Every day 02:00 CET · Local")
    }

    @Test func newerLastFireErrorSupersedesOlderExecutionFailureWhileNewerExecutionFailureWins() {
        let now = Self.iso("2026-12-18T10:00:00+01:00")
        let olderRunAt = Self.iso("2026-12-18T02:00:00+01:00")
        let newerFireAt = Self.iso("2026-12-18T06:00:01+01:00")

        // Real Hermes stamps `last_fire_error` without clearing an older `last_status: "error"` / `last_error`.
        let newerFireJob = CronJob(
            id: "job_newer_fire",
            name: "Nightly index build",
            scheduleDisplay: "every day at 06:00",
            lastRunAt: olderRunAt,
            lastStatus: "error",
            lastError: "Older model timeout",
            lastFireError: "Scheduler offline",
            lastFireErrorAt: newerFireAt,
            deliver: "local",
            timezone: "Europe/Zagreb"
        )
        let newerFireDiagnosis = RoutineDeliveryDiagnosis.diagnose(job: newerFireJob, now: now, fallbackTimeZone: Self.utc)
        #expect(newerFireDiagnosis.kind == .didNotStart)
        #expect(newerFireDiagnosis.detail?.contains("Scheduler offline") == true)

        // Conversely, an execution failure that occurred AFTER an older fire error wins.
        let newerExecJob = CronJob(
            id: "job_newer_exec",
            name: "Nightly index build",
            scheduleDisplay: "every day at 06:00",
            lastRunAt: newerFireAt,
            lastStatus: "error",
            lastError: "Newer tool crash",
            lastFireError: "Older scheduler hiccup",
            lastFireErrorAt: olderRunAt,
            deliver: "local",
            timezone: "Europe/Zagreb"
        )
        let newerExecDiagnosis = RoutineDeliveryDiagnosis.diagnose(job: newerExecJob, now: now, fallbackTimeZone: Self.utc)
        #expect(newerExecDiagnosis.kind == .executionFailed)
        #expect(newerExecDiagnosis.detail?.contains("Newer tool crash") == true)
    }

    @Test func ranWithoutOutputIsCleanNeutralAndNotAnError() {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let ranAt = Self.iso("2026-12-18T06:00:00+01:00")
        let job = CronJob(
            id: "job_nas_quiet",
            name: "Check NAS backups",
            scheduleDisplay: "every day at 06:00",
            nextRunAt: Self.iso("2026-12-19T06:00:00+01:00"),
            lastRunAt: ranAt,
            lastStatus: "ok",
            deliver: "bot-chat",
            timezone: "Europe/Zagreb"
        )
        let silentRun = CronRun(
            sessionID: "cron_job_nas_quiet_1",
            startedAt: ranAt,
            endedAt: ranAt.addingTimeInterval(4),
            summary: nil,
            failed: false,
            messageCount: 0,
            profile: "researcher",
            endReason: "cron_complete"
        )

        #expect(silentRun.ranWithoutOutput)
        #expect(silentRun.isEmpty)
        // Existing empty-run filtering contract stays intact.
        #expect(ScheduledRuns.shown([silentRun]).isEmpty)

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(job: job, lastRun: silentRun, now: now, fallbackTimeZone: Self.utc)
        #expect(diagnosis.kind == .ranWithoutOutput)
        #expect(diagnosis.tone == .neutral)
        #expect(diagnosis.badgeText == "Ran · No output")
        #expect(!diagnosis.isError)
        #expect(diagnosis.headline == "Ran without output · 06:00 CET · 4s")
        #expect(diagnosis.detail == "Completed cleanly with nothing new to post · Not an error")
        #expect(diagnosis.execution.outcome == .succeededWithoutOutput)
        #expect(diagnosis.delivery.outcome == .suppressed)
        #expect(diagnosis.repairDraft == nil)
    }

    @Test func cronOutputStatusDocsAndIncompleteRunsClassifyAccurately() throws {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let ranAt = Self.iso("2026-12-18T06:00:00+01:00")
        let job = CronJob(
            id: "job_monitor",
            name: "Check NAS snapshots",
            scheduleDisplay: "every day at 06:00",
            lastRunAt: ranAt,
            lastStatus: "ok",
            deliver: "local",
            timezone: "Europe/Zagreb"
        )

        // Real Hermes `cron_output` doc preview for unchanged monitor / silent script runs.
        let noChangeDocJSON = """
        {
            "source": "cron_output",
            "title": "Check NAS snapshots",
            "preview": "# Check NAS snapshots (job_monitor) **Status:** no_change (agent run suppressed)",
            "started_at": 1797570000,
            "ended_at": 1797570004,
            "message_count": 0
        }
        """
        let noChangeRun = CronRun(json: try JSONDecoder().decode(JSONValue.self, from: Data(noChangeDocJSON.utf8)))
        #expect(!noChangeRun.failed)
        #expect(noChangeRun.ranWithoutOutput)
        let noChangeDiagnosis = RoutineDeliveryDiagnosis.diagnose(job: job, lastRun: noChangeRun, now: now, fallbackTimeZone: Self.utc)
        #expect(noChangeDiagnosis.kind == .ranWithoutOutput)
        #expect(!noChangeDiagnosis.isError)

        let silentDocJSON = """
        {
            "source": "cron_output",
            "title": "Check NAS snapshots",
            "preview": "# Check NAS snapshots (job_monitor) **Status:** silent (empty output)",
            "started_at": 1797570000,
            "ended_at": 1797570004,
            "message_count": 0
        }
        """
        let silentDocRun = CronRun(json: try JSONDecoder().decode(JSONValue.self, from: Data(silentDocJSON.utf8)))
        #expect(!silentDocRun.failed)
        #expect(silentDocRun.ranWithoutOutput)

        // Real Hermes books interrupted/crashed empty sessions as `cron_incomplete_no_output`:
        // must be marked failed and never classified as a clean silent run.
        let incompleteJSON = """
        {
            "id": "cron_crashed_1",
            "source": "cron",
            "started_at": 1797570000,
            "ended_at": 1797570012,
            "message_count": 0,
            "preview": null,
            "end_reason": "cron_incomplete_no_output"
        }
        """
        let incompleteRun = CronRun(json: try JSONDecoder().decode(JSONValue.self, from: Data(incompleteJSON.utf8)))
        #expect(incompleteRun.failed)
        #expect(!incompleteRun.ranWithoutOutput)
        #expect(!incompleteRun.isEmpty)
        let incompleteDiagnosis = RoutineDeliveryDiagnosis.diagnose(job: job, lastRun: incompleteRun, now: now, fallbackTimeZone: Self.utc)
        #expect(incompleteDiagnosis.kind != .ranWithoutOutput)
    }

    @Test func silentMarkerRunClassifiesAsRanWithoutOutputWhenLastStatusIsOK() {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let ranAt = Self.iso("2026-12-18T06:00:00+01:00")
        let job = CronJob(
            id: "job_silent",
            name: "Weekly newsletter draft",
            scheduleDisplay: "0 6 * * *",
            lastRunAt: ranAt,
            lastStatus: "ok",
            deliver: "bot-chat",
            timezone: "Europe/Zagreb"
        )
        let silentRun = CronRun(
            sessionID: "cron_silent_1",
            startedAt: ranAt,
            endedAt: ranAt.addingTimeInterval(4),
            summary: "[SILENT]",
            failed: false,
            messageCount: 2
        )

        #expect(silentRun.ranWithoutOutput)
        let diagnosis = RoutineDeliveryDiagnosis.diagnose(job: job, lastRun: silentRun, now: now, fallbackTimeZone: Self.utc)
        #expect(diagnosis.kind == .ranWithoutOutput)
        #expect(!diagnosis.isError)
        #expect(diagnosis.tone == .neutral)
    }

    @Test func wrongProfileMismatchCarriesFixMetadata() {
        let now = Self.iso("2026-12-18T08:00:00+01:00")
        let job = CronJob(
            id: "job_wrong_profile",
            name: "[bot:researcher] Research paper triage",
            scheduleDisplay: "every day at 08:30",
            nextRunAt: Self.iso("2026-12-19T08:30:00+01:00"),
            lastStatus: "ok",
            deliver: "bot-chat:researcher",
            timezone: "Europe/Zagreb"
        )

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(
            job: job,
            runningProfile: "default",
            ownerDisplayName: "Research Buddy",
            now: now,
            fallbackTimeZone: Self.utc
        )

        #expect(diagnosis.kind == .wrongProfile)
        #expect(diagnosis.tone == .caution)
        #expect(diagnosis.badgeText == "Wrong profile")
        #expect(!diagnosis.isError)
        #expect(diagnosis.headline == "Wrong profile · Runs in default")
        #expect(diagnosis.detail == "Target is Research Buddy (@researcher) · Move routine profile")

        let mismatch = diagnosis.profileMismatch
        #expect(mismatch?.runningProfile == "default")
        #expect(mismatch?.targetProfile == "researcher")
        #expect(mismatch?.fixActionTitle == "Fix")
        #expect(diagnosis.repairDraft?.autoSends == false)
        #expect(diagnosis.repairDraft?.autoReruns == false)
        #expect(diagnosis.repairDraft?.body.contains("move it to researcher") == true)
    }

    @Test func controlSocketNoAnswerClassifiesAsRetryUncertainAndNeverAutoRetries() {
        let refusal = RoutineRefusal.runNow(BackendClient.Failure.http(503, "gateway_unavailable: control_socket_no_answer"))
        #expect(refusal == .gatewayDidNotAnswer)
        #expect(refusal?.code == "control_socket_no_answer")
        #expect(refusal?.isRetryUncertain == true)
        #expect(refusal?.shouldAutoRetry == false)

        let serverRefusal = RoutineRefusal.runNow(HermesError.server(status: 503, code: nil, message: "gateway_unavailable: control_socket_no_answer"))
        #expect(serverRefusal == .gatewayDidNotAnswer)

        let routine = BotRoutine(
            id: "job_no_answer",
            title: "Hourly status ping",
            taggedBot: "researcher",
            schedule: "every 1h",
            deliver: "bot-chat",
            timezone: "Europe/Zagreb",
            lastStatus: "ok"
        )

        let diagnosis = RoutineDeliveryDiagnosis.diagnose(
            routine: routine,
            runningProfile: "researcher",
            refusal: refusal,
            now: Self.iso("2026-12-18T08:00:00+01:00"),
            fallbackTimeZone: Self.utc
        )

        #expect(diagnosis.kind == .retryUncertain)
        #expect(diagnosis.tone == .caution)
        #expect(diagnosis.badgeText == "May still start")
        #expect(!diagnosis.shouldAutoRetry)
        #expect(diagnosis.headline == "Run may still start · Not retried")
        #expect(diagnosis.detail == "control_socket_no_answer · Check Past runs first to avoid duplicate side effects.")
        #expect(diagnosis.execution.outcome == .retryUncertain)
    }

    @Test func runningPausedExecutionFailedAndScheduledStatesStayDistinct() {
        let now = Self.iso("2026-12-18T08:00:24+01:00")
        let started = Self.iso("2026-12-18T08:00:00+01:00")

        let running = RoutineDeliveryDiagnosis.diagnose(
            job: CronJob(id: "r1", name: "Live job", scheduleDisplay: "every 1h", timezone: "Europe/Zagreb", runningSince: started),
            now: now,
            fallbackTimeZone: Self.utc
        )
        #expect(running.kind == .running(since: started))
        #expect(running.tone == .active)
        #expect(running.runningHeadline(now: now) == "Running now · 24 s")
        #expect(running.headline == "Running now · 24 s")

        let failed = RoutineDeliveryDiagnosis.diagnose(
            job: CronJob(id: "r2", name: "Broken job", scheduleDisplay: "0 6 * * *", lastRunAt: started, lastStatus: "blocked_config", lastError: "No API key configured", timezone: "Europe/Zagreb"),
            now: now,
            fallbackTimeZone: Self.utc
        )
        #expect(failed.kind == .executionFailed)
        #expect(failed.tone == .danger)
        #expect(failed.execution.outcome == .failed)
        #expect(failed.delivery.outcome == .notApplicable)

        let paused = RoutineDeliveryDiagnosis.diagnose(
            job: CronJob(id: "r3", name: "Paused job", scheduleDisplay: "0 6 * * *", enabled: false, state: "paused", pausedReason: "Paused by user", timezone: "Europe/Zagreb"),
            now: now,
            fallbackTimeZone: Self.utc
        )
        #expect(paused.kind == .paused)
        #expect(paused.tone == .caution)
        #expect(paused.nextRunLabel == "Paused")
        #expect(!paused.isError)

        let scheduled = RoutineDeliveryDiagnosis.diagnose(
            job: CronJob(id: "r4", name: "Healthy job", scheduleDisplay: "0 7 * * *", nextRunAt: Self.iso("2026-12-19T07:00:00+01:00"), lastRunAt: started, lastStatus: "ok", timezone: "Europe/Zagreb"),
            now: now,
            fallbackTimeZone: Self.utc
        )
        #expect(scheduled.kind == .scheduled)
        #expect(scheduled.tone == .neutral)
        #expect(scheduled.badgeText == nil)
        #expect(!scheduled.isError)
        #expect(scheduled.execution.outcome == .succeeded)
        #expect(scheduled.delivery.outcome == .delivered)
    }

    // MARK: - Explicit IANA Timezone Formatting

    @Test func explicitTimezoneFormattingCoversWinterSummerMultipleZonesAndFallback() {
        // Europe/Zagreb winter (CET) -> Tomorrow.
        let winterNow = Self.iso("2026-12-18T08:00:00+01:00")
        let winterNext = Self.iso("2026-12-19T07:30:00+01:00")
        #expect(
            RoutineScheduleFormatter.nextRunLabel(winterNext, now: winterNow, timeZoneIdentifier: "Europe/Zagreb", fallbackTimeZone: Self.utc)
            == "Tomorrow 07:30 CET (Europe/Zagreb)"
        )

        // Europe/Zagreb summer (CEST) -> Today.
        let summerNow = Self.iso("2026-07-10T06:00:00+02:00")
        let summerNext = Self.iso("2026-07-10T07:30:00+02:00")
        #expect(
            RoutineScheduleFormatter.nextRunLabel(summerNext, now: summerNow, timeZoneIdentifier: "Europe/Zagreb", fallbackTimeZone: Self.utc)
            == "Today 07:30 CEST (Europe/Zagreb)"
        )

        // America/New_York winter (EST) & summer (EDT).
        let nyWinterNow = Self.iso("2026-12-18T14:00:00Z") // 09:00 EST
        let nyWinterNext = Self.iso("2026-12-19T14:00:00Z") // Tomorrow 09:00 EST
        #expect(
            RoutineScheduleFormatter.nextRunLabel(nyWinterNext, now: nyWinterNow, timeZoneIdentifier: "America/New_York", fallbackTimeZone: Self.utc)
            == "Tomorrow 09:00 EST (America/New_York)"
        )

        let nySummerNow = Self.iso("2026-07-10T12:00:00Z") // 08:00 EDT
        let nySummerNext = Self.iso("2026-07-10T13:30:00Z") // Today 09:30 EDT
        #expect(
            RoutineScheduleFormatter.nextRunLabel(nySummerNext, now: nySummerNow, timeZoneIdentifier: "America/New_York", fallbackTimeZone: Self.utc)
            == "Today 09:30 EDT (America/New_York)"
        )

        // Asia/Tokyo (JST).
        let tokyoNow = Self.iso("2026-12-18T10:00:00+09:00")
        let tokyoNext = Self.iso("2026-12-19T08:15:00+09:00")
        #expect(
            RoutineScheduleFormatter.nextRunLabel(tokyoNext, now: tokyoNow, timeZoneIdentifier: "Asia/Tokyo", fallbackTimeZone: Self.utc)
            == "Tomorrow 08:15 JST (Asia/Tokyo)"
        )

        // UTC avoids duplicate "UTC (UTC)".
        #expect(
            RoutineScheduleFormatter.nextRunLabel(Self.iso("2026-12-19T07:30:00Z"), now: Self.iso("2026-12-18T08:00:00Z"), timeZoneIdentifier: "UTC", fallbackTimeZone: Self.newYork)
            == "Tomorrow 07:30 UTC"
        )

        // Missing or invalid IANA identifier explicitly falls back to injected device timezone.
        let fallbackResolved = RoutineScheduleFormatter.resolveTimeZone(ianaIdentifier: "Mars/Olympus_Mons", fallback: Self.newYork)
        #expect(!fallbackResolved.isExplicitJobTimeZone)
        #expect(fallbackResolved.identifier == "America/New_York")
        #expect(
            RoutineScheduleFormatter.nextRunLabel(nyWinterNext, now: nyWinterNow, timeZoneIdentifier: nil, fallbackTimeZone: Self.newYork)
            == "Tomorrow 09:00 EST (America/New_York)"
        )
    }

    @Test func nextRunLabelHandlesYesterdayWeekdayAndFarDatesInTargetTimeZone() {
        let now = Self.iso("2026-12-18T10:00:00+01:00") // Friday
        let yesterday = Self.iso("2026-12-17T07:30:00+01:00")
        let threeDaysAgo = Self.iso("2026-12-15T07:30:00+01:00") // Tuesday (past: must not look like upcoming Tuesday)
        let monday = Self.iso("2026-12-21T07:30:00+01:00")
        let nextMonth = Self.iso("2027-01-12T07:30:00+01:00")

        #expect(RoutineScheduleFormatter.nextRunLabel(yesterday, now: now, timeZoneIdentifier: "Europe/Zagreb") == "Yesterday 07:30 CET (Europe/Zagreb)")
        #expect(RoutineScheduleFormatter.nextRunLabel(threeDaysAgo, now: now, timeZoneIdentifier: "Europe/Zagreb") == "15 Dec, 07:30 CET (Europe/Zagreb)")
        #expect(RoutineScheduleFormatter.nextRunLabel(monday, now: now, timeZoneIdentifier: "Europe/Zagreb") == "Monday 07:30 CET (Europe/Zagreb)")
        #expect(RoutineScheduleFormatter.nextRunLabel(nextMonth, now: now, timeZoneIdentifier: "Europe/Zagreb") == "12 Jan, 07:30 CET (Europe/Zagreb)")
    }

    // MARK: - Sanitized Unsent Repair Draft Builder

    @Test func repairDraftStripsKeysTokensWebhooksAndLocalPathsWhilePreservingSafeDiagnostics() {
        // Assemble synthetic credential shapes at runtime so static secret scanners do not flag the fixture.
        let telegramToken = ["bot", "123456789", ":", "AAHSecretBotToken_", "1234567890abcdef"].joined()
        let jwt = ["eyJhbGciOiJIUzI1NiIs", "InR5cCI6IkpXVCJ9", ".secretpayload"].joined()
        let openaiKey = ["sk-proj-", "abc123456789XYZ"].joined()
        let githubToken = ["ghp_", "1234567890abcdefghij"].joined()
        let googleKey = ["AIzaSyD-", "1234567890abcdefg"].joined()
        let xaiKey = ["xai-", "secret987654321"].joined()
        let slackToken = ["xoxb-", "1234567890-abcdef123456"].joined()
        let webhookSecret = ["whsec_", "supersecret123"].joined()
        let slackHook = ["https://hooks.slack.com/services/", "T00000000/", "B00000000/", "XXXXXXXXXXXXXXXXXXXX"].joined()
        let rawError = """
        POST https://api.telegram.org/\(telegramToken)/sendMessage failed (403 Forbidden)
        Authorization: Bearer \(jwt)
        keys: \(openaiKey), \(githubToken), \(googleKey), \(xaiKey)
        slack: \(slackToken) webhook_secret=\(webhookSecret)
        hooks: \(slackHook)
        paths: /Users/alice/.hermes/config.yaml /home/bob/bots/token.json ~/.hermes/.env
        """

        let sanitized = RoutineRepairSanitizer.sanitize(rawError, maxLength: 600)
        #expect(sanitized.redacted)
        #expect(!sanitized.text.contains("AAHSecretBotToken"))
        #expect(!sanitized.text.contains("eyJhbGciOiJIUzI1NiIs"))
        #expect(!sanitized.text.contains("sk-proj-"))
        #expect(!sanitized.text.contains("ghp_1234567890"))
        #expect(!sanitized.text.contains("AIzaSyD-"))
        #expect(!sanitized.text.contains("xai-secret"))
        #expect(!sanitized.text.contains("xoxb-1234567890"))
        #expect(!sanitized.text.contains("whsec_supersecret"))
        #expect(!sanitized.text.contains("T00000000/B00000000"))
        #expect(!sanitized.text.contains("/Users/alice"))
        #expect(!sanitized.text.contains("/home/bob"))
        #expect(!sanitized.text.contains("~/.hermes"))
        #expect(!sanitized.text.contains("\n"))
        #expect(sanitized.text.contains("403 Forbidden"))
    }

    @Test func repairDraftIsStrictlyUnsentNeverAutoRerunsAndKeepsTimezoneAndTarget() {
        let draft = RoutineRepairDraft.build(
            routineName: "Morning papers",
            profile: "researcher",
            scheduleSummary: "07:30 CET (Europe/Zagreb)",
            deliveryTarget: RoutineDeliveryTarget.parse("telegram:481920"),
            failureReason: "telegram:481920 rejected (403 Forbidden) using /Users/alice/.hermes/.env and token=secret_token_999"
        )

        #expect(draft.title == "Repair draft · Review first")
        #expect(draft.badge == "Unsent draft")
        #expect(!draft.autoSends)
        #expect(!draft.autoReruns)
        #expect(draft.wasRedacted)
        #expect(draft.body.contains("Morning papers"))
        #expect(draft.body.contains("profile: researcher"))
        #expect(draft.body.contains("07:30 CET (Europe/Zagreb)"))
        #expect(draft.body.contains("telegram:481920"))
        #expect(draft.body.contains("403 Forbidden"))
        #expect(draft.body.contains("without rerunning today's job"))
        #expect(!draft.body.contains("/Users/alice"))
        #expect(!draft.body.contains("secret_token_999"))
    }

    @Test func sanitizerLeavesCleanDiagnosticTextUnredacted() {
        let clean = RoutineRepairSanitizer.sanitize("telegram:481920 rejected (403 Forbidden: bot removed from chat) in Europe/Zagreb")
        #expect(!clean.redacted)
        #expect(clean.text == "telegram:481920 rejected (403 Forbidden: bot removed from chat) in Europe/Zagreb")

        let proseToken = RoutineRepairSanitizer.sanitize("HTTP 401 invalid token: reconnect in Telegram")
        #expect(!proseToken.redacted)
        #expect(proseToken.text == "HTTP 401 invalid token: reconnect in Telegram")

        let jsonSecret = RoutineRepairSanitizer.sanitize(
            #"{"token": "raw_json_secret_42", "api_key": "raw_key_123", "password": "pw_secret", "x-api-key": "raw_xkey", "ok": false}"#
        )
        #expect(jsonSecret.redacted)
        #expect(!jsonSecret.text.contains("raw_json_secret_42"))
        #expect(!jsonSecret.text.contains("raw_key_123"))
        #expect(!jsonSecret.text.contains("pw_secret"))
        #expect(!jsonSecret.text.contains("raw_xkey"))

        let pythonDictSecret = RoutineRepairSanitizer.sanitize(
            "{'token': 'raw_py_secret', 'api_key': 'raw_py_key', 'password': 'py_pw', 'status': 403}"
        )
        #expect(pythonDictSecret.redacted)
        #expect(!pythonDictSecret.text.contains("raw_py_secret"))
        #expect(!pythonDictSecret.text.contains("raw_py_key"))
        #expect(!pythonDictSecret.text.contains("py_pw"))
        #expect(pythonDictSecret.text.contains("403"))

        // targetProfileForMismatch redaction propagates to draft.wasRedacted, body, and targetProfile.
        let mismatchDraft = RoutineRepairDraft.build(
            routineName: "Paper triage",
            profile: "default",
            scheduleSummary: "08:30 CET (Europe/Zagreb)",
            deliveryTarget: RoutineDeliveryTarget.parse("bot-chat:researcher"),
            failureReason: nil,
            kind: .wrongProfile,
            targetProfileForMismatch: "/Users/alice/researcher"
        )
        #expect(mismatchDraft.wasRedacted)
        #expect(!mismatchDraft.body.contains("/Users/alice"))
        #expect(mismatchDraft.targetProfile?.contains("/Users/alice") == false)
    }

    // MARK: - Backward-Compatible JSON Decoding

    @Test func olderGatewayCronJobPayloadDecodesWithoutWave2DFields() throws {
        let legacyJSON = """
        {
            "id": "job_legacy",
            "name": "Legacy backup",
            "prompt": "Check disk space.",
            "schedule_display": "every 6h",
            "enabled": true,
            "state": "scheduled",
            "last_status": "ok",
            "deliver": "local"
        }
        """
        let job = try JSONDecoder().decode(CronJob.self, from: Data(legacyJSON.utf8))
        #expect(job.id == "job_legacy")
        #expect(job.timezone == nil)
        #expect(job.lastDeliveryError == nil)
        #expect(job.lastDeliveryUnverified.isEmpty)
        #expect(job.lastFireError == nil)
        #expect(job.lastFireErrorAt == nil)
        #expect(!job.deliveryFailed)
        #expect(!job.missedRun)
    }

    @Test func cronJobDecodesFireErrorAsObjectOrStringAndTimezoneFromTopLevelOrSchedule() throws {
        let objectFireJSON = """
        {
            "id": "j_obj",
            "name": "Index build",
            "schedule": {"kind": "cron", "display": "0 2 * * *", "timezone": "America/New_York"},
            "last_fire_error": {"at": "2026-12-18T02:00:01-05:00", "detail": "Scheduler offline"},
            "last_delivery_unverified": ["telegram:481920"]
        }
        """
        let objJob = try JSONDecoder().decode(CronJob.self, from: Data(objectFireJSON.utf8))
        #expect(objJob.timezone == "America/New_York")
        #expect(objJob.lastFireError == "Scheduler offline")
        #expect(objJob.lastFireErrorAt == Self.iso("2026-12-18T02:00:01-05:00"))
        #expect(objJob.lastDeliveryUnverified == ["telegram:481920"])

        let stringFireJSON = """
        {
            "id": "j_str",
            "name": "Index build",
            "timezone": "Europe/Zagreb",
            "schedule_display": "0 2 * * *",
            "last_fire_error": "control socket unavailable"
        }
        """
        let strJob = try JSONDecoder().decode(CronJob.self, from: Data(stringFireJSON.utf8))
        #expect(strJob.timezone == "Europe/Zagreb")
        #expect(strJob.lastFireError == "control socket unavailable")
        #expect(strJob.lastFireErrorAt == nil)
        #expect(strJob.missedRun)
    }
}
