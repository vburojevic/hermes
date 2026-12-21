import Foundation

/// Hermes's refusals of a routine's Run Now and Pause, in plain words (`docs/tasks.md` §1). Run Now
/// is the dashboard's `POST /api/cron/jobs/{id}/trigger` (`hermes_cli/web_routers/cron.py`,
/// `web_server_cron.py` `_run_cron_job_on_gateway`); Pause is `cron.manage`, whose tool refuses a
/// finished routine with the same words the dashboard's 409 carries (`cron/jobs.py` `pause_job`).
public enum RoutineRefusal: LocalizedError, Equatable, Sendable {
    /// No gateway runs this Bot's routines: 503 `gateway_unavailable: gateway_<state>:<reason>`.
    case gatewayNotRunning
    /// The gateway took the request and never answered (503 `gateway_unavailable:
    /// control_socket_no_answer`). Hermes doesn't retry it, so the run may still start.
    case gatewayDidNotAnswer
    /// A run is already going, or another scheduler claimed this one (409).
    case alreadyRunning
    /// The routine has finished and has no runs left to pause.
    case finished

    /// Stable Hermes refusal identifier for diagnostics and status cards.
    public var code: String {
        switch self {
        case .gatewayNotRunning: "gateway_unavailable"
        case .gatewayDidNotAnswer: "control_socket_no_answer"
        case .alreadyRunning: "already_running"
        case .finished: "finished"
        }
    }

    /// True when the gateway accepted the trigger request without answering (`control_socket_no_answer`).
    /// Callers must check Past runs first and never retry automatically.
    public var isRetryUncertain: Bool { self == .gatewayDidNotAnswer }

    /// Routine trigger and pause refusals never auto-retry (`docs/tasks.md` §1).
    public var shouldAutoRetry: Bool { false }

    /// Short card headline matching the Wave 2D routine status taxonomy (`blocks/polish-routines.elyx`).
    public var shortTitle: String {
        switch self {
        case .gatewayNotRunning:
            String(localized: "Gateway isn't running")
        case .gatewayDidNotAnswer:
            String(localized: "Run may still start · Not retried")
        case .alreadyRunning:
            String(localized: "Already running")
        case .finished:
            String(localized: "Routine has finished")
        }
    }

    /// Scoped next-step guidance for the refusal card.
    public var guidance: String {
        switch self {
        case .gatewayNotRunning:
            String(localized: "Start the gateway on the computer that runs Hermes, then try again.")
        case .gatewayDidNotAnswer:
            String(localized: "control_socket_no_answer · Check Past runs first to avoid duplicate side effects.")
        case .alreadyRunning:
            String(localized: "A run is already in progress. Wait for it to finish before running again.")
        case .finished:
            String(localized: "It has no scheduled runs left, so there's nothing to pause.")
        }
    }

    public var errorDescription: String? {
        switch self {
        case .gatewayNotRunning:
            String(localized: "The gateway that runs this Bot's routines isn't running. Start it on the computer that runs Hermes, then try again.")
        case .gatewayDidNotAnswer:
            String(localized: "The gateway didn't answer in time. The run may still start, so check its runs before trying again.")
        case .alreadyRunning:
            String(localized: "It's already running.")
        case .finished:
            String(localized: "It has finished and has no runs left, so there's nothing to pause.")
        }
    }

    /// Run Now's refusal, or nil when the error's own words are the best there are.
    public static func runNow(_ error: any Error) -> RoutineRefusal? {
        switch error {
        case BackendClient.Failure.http(503, let detail?) where detail.hasPrefix("gateway_unavailable"),
             HermesError.server(status: 503, _, let detail?) where detail.hasPrefix("gateway_unavailable"):
            detail.contains("control_socket_no_answer") ? .gatewayDidNotAnswer : .gatewayNotRunning
        case BackendClient.Failure.http(409, let detail?) where detail.lowercased().contains("already running"),
             HermesError.server(status: 409, _, let detail?) where detail.lowercased().contains("already running"):
            .alreadyRunning
        default:
            nil
        }
    }

    /// Pause's refusal, or nil when the error's own words are the best there are.
    public static func pause(_ error: any Error) -> RoutineRefusal? {
        let message: String? = switch error {
        case HermesError.server(_, _, let message?): message
        case BackendClient.Failure.http(409, let detail?): detail
        default: nil
        }
        guard let message = message?.lowercased() else { return nil }
        return message.hasPrefix("cannot pause") && message.contains("has finished") ? .finished : nil
    }
}
