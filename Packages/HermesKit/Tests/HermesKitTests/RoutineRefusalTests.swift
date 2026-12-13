import Testing
@testable import HermesKit

/// Run Now and Pause refusals as Hermes 1.0 words them (`hermes_cli/web_server_cron.py`,
/// `web_routers/cron.py`, `cron/jobs.py` `pause_job`), in plain words (`docs/tasks.md` §1).
struct RoutineRefusalTests {
    @Test func runNowWithNoGatewaySaysToStartIt() {
        let error = BackendClient.Failure.http(503, "gateway_unavailable: gateway_stopped:not_ready")
        #expect(RoutineRefusal.runNow(error) == .gatewayNotRunning)
    }

    @Test func runNowTheGatewayTookButNeverAnsweredMayStillRun() {
        let error = BackendClient.Failure.http(503, "gateway_unavailable: control_socket_no_answer")
        #expect(RoutineRefusal.runNow(error) == .gatewayDidNotAnswer)
    }

    @Test func runNowOnARunningRoutineSaysSo() {
        let error = BackendClient.Failure.http(409, "Job is already running or was claimed by another scheduler")
        #expect(RoutineRefusal.runNow(error) == .alreadyRunning)
    }

    @Test func otherRefusalsKeepHermesWords() {
        // A proxy's 503 with no detail is a busy dashboard, not a missing gateway.
        #expect(RoutineRefusal.runNow(BackendClient.Failure.http(503, nil)) == nil)
        #expect(RoutineRefusal.runNow(BackendClient.Failure.http(409, "Profile 'ops' runs on another computer.")) == nil)
        #expect(RoutineRefusal.pause(HermesError.server(status: 400, code: nil, message: "Job with ID or name 'x' not found.")) == nil)
    }

    @Test func pausingAFinishedRoutineSaysThereIsNothingToPause() {
        let words = "Cannot pause 'Morning briefing': it has finished and has no scheduled runs left."
        #expect(RoutineRefusal.pause(HermesError.server(status: 400, code: nil, message: words)) == .finished)
        #expect(RoutineRefusal.pause(BackendClient.Failure.http(409, words)) == .finished)
    }
}
