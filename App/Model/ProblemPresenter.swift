import HermesKit
import SwiftUI

/// Drives one error view (`docs/errors.md` §2, §3.1): the problem it shows, the "What Hermes
/// checked" rows, and Check Again, which walks the connection ladder again and updates the
/// problem in place as each step answers. The views only draw what this holds.
@Observable
final class ProblemPresenter {
    /// What the view shows; nil once a check found nothing wrong.
    private(set) var problem: Problem?
    /// "What Hermes checked", empty when the problem isn't one the ladder finds.
    private(set) var rows: [ProblemCheckRow]
    private(set) var isChecking = false

    /// What happens on an action the presenter doesn't do itself (Edit Gateway…, Try Again…).
    var onAction: (Problem.Action) -> Void
    /// A check found nothing wrong: the place showing the error can put it away.
    var onRecovered: () -> Void

    private let url: URL?
    private let context: Problem.Context
    private let steps: [ConnectionCheck.Step]
    private let environment: ConnectionCheck.Environment?
    /// The place's own words for a problem Check Again finds, such as `Problem.inBotChat`.
    private let wording: (Problem) -> Problem
    private var results: [ConnectionCheck.StepResult] = []
    private var tailnet: Bool?
    private var check: ConnectionCheck?
    private var running: Task<Void, Never>?
    /// A check that's cancelled or replaced halfway gives up when it wakes to a newer one.
    private var generation = 0

    /// `url` and `environment` are what Check Again probes; without them it goes to `onAction`.
    init(
        problem: Problem, url: URL? = nil, context: Problem.Context, environment: ConnectionCheck.Environment? = nil,
        signsIn: Bool = true, wording: @escaping (Problem) -> Problem = { $0 },
        onAction: @escaping (Problem.Action) -> Void = { _ in }, onRecovered: @escaping () -> Void = {}
    ) {
        self.problem = problem
        self.url = url
        self.context = context
        self.environment = environment
        self.wording = wording
        self.onAction = onAction
        self.onRecovered = onRecovered
        steps = url.map { ProblemChecklist.steps(for: $0, signsIn: signsIn && environment?.signIn != nil) } ?? []
        rows = ProblemChecklist.rows(implying: problem, steps: steps, context: context) ?? []
    }

    /// Whether Check Again runs the checks here, rather than handing them to the caller.
    var checksHere: Bool { url != nil && environment != nil }

    // MARK: Actions

    func perform(_ action: Problem.Action) {
        switch action {
        case .checkAgain where checksHere: checkAgain()
        case .openSettings(let page): DeviceSetup.openSettings(page == .localNetwork ? .localNetwork : .app)
        case .copyDetails: copyDetails()
        case .copySteps: copySteps()
        default: onAction(action)
        }
    }

    /// Copies the details part: the error's domain and code, never an address or a key.
    func copyDetails() {
        guard let detail = problem?.detail else { return }
        Pasteboard.copy(detail.text)
    }

    /// Copies the fix as numbered steps, to follow on the computer running Hermes.
    func copySteps() {
        guard let fix = problem?.fix, !fix.isEmpty else { return }
        Pasteboard.copy(fix.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n"))
    }

    /// Walks the ladder again. Each step's answer updates the rows as it arrives; the finished
    /// report replaces the problem, or reports the recovery.
    func checkAgain() {
        guard let url, let environment else { return onAction(.checkAgain) }
        stop()
        let mine = generation
        let check = ConnectionCheck(url: url, context: context, environment: environment)
        self.check = check
        results = []
        tailnet = nil
        isChecking = true
        rebuildRows()
        running = Task { [weak self] in
            let (answers, answered) = AsyncStream.makeStream(of: ConnectionCheck.StepResult.self)
            let walk = Task {
                let report = await check.run { answered.yield($0) }
                answered.finish()
                return report
            }
            for await result in answers {
                self?.received(result, generation: mine)
            }
            let report = await walk.value
            self?.finished(report, generation: mine)
        }
    }

    /// Stops a check that's running, when the view goes away or a newer one starts.
    func stop() {
        generation += 1
        running?.cancel()
        running = nil
        if let check {
            Task { await check.cancel() }
        }
        check = nil
        if isChecking {
            isChecking = false
            rebuildRows()
        }
    }

    // MARK: Results

    private func received(_ result: ConnectionCheck.StepResult, generation mine: Int) {
        guard mine == generation, isChecking else { return }
        results.removeAll { $0.step == result.step }
        results.append(result)
        rebuildRows()
    }

    private func finished(_ report: ConnectionCheck.Report?, generation mine: Int) {
        guard mine == generation, let report else { return }
        running = nil
        check = nil
        results = report.steps
        tailnet = report.tailnet
        isChecking = false
        let found = report.problem.map(wording)
        problem = found
        rebuildRows()
        if let found {
            AccessibilityNotification.Announcement(found.headline).post()
        } else {
            AccessibilityNotification.Announcement(String(localized: "Connected")).post()
            onRecovered()
        }
    }

    private func rebuildRows() {
        guard !steps.isEmpty else { return }
        if !isChecking, results.isEmpty, let problem {
            rows = ProblemChecklist.rows(implying: problem, steps: steps, context: context) ?? []
            return
        }
        rows = ProblemChecklist.rows(
            steps: steps, results: results, running: isChecking, context: context, tailnet: tailnet)
    }
}

extension ClientApp.Device {
    /// This device, iPad included, for the words of a problem ("on this iPad").
    static var current: ClientApp.Device {
        #if os(macOS)
        .mac
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #endif
    }
}
