import Foundation

/// One line of "What Hermes checked" (`docs/errors.md` §3.1): a step of the connection ladder, how
/// far it got, and the short word the error views show beside it.
public struct ProblemCheckRow: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        case passed, failed, checking
        /// A step after the one that failed, or one the run hasn't reached yet.
        case notReached
    }

    public let step: ConnectionCheck.Step
    public let state: State
    public let label: String
    /// "Port 8642", "No answer"; nil when there's nothing to add.
    public let value: String?

    public var id: ConnectionCheck.Step { step }

    /// What VoiceOver reads for the row: "Tailscale name lookup, failed, no answer".
    public var accessibilityLabel: String {
        let word = switch state {
        case .passed: String(localized: "passed")
        case .failed: String(localized: "failed")
        case .checking: String(localized: "checking")
        case .notReached: String(localized: "not reached")
        }
        return ([label, word] + [value].compactMap { $0?.lowercased() }).joined(separator: ", ")
    }
}

/// Turns a connection check's results, finished or still arriving, into the rows the error views
/// draw. Kept out of the views so it can be tested here.
public enum ProblemChecklist {
    /// The steps that apply to an address: TLS only for https, the sign-in only when there's a key
    /// or a sign-in to check, as `ConnectionCheck` runs them.
    public static func steps(for url: URL, signsIn: Bool) -> [ConnectionCheck.Step] {
        ConnectionCheck.Step.walked.filter { step in
            switch step {
            case .tls: ConnectionCheck.isSecure(url)
            case .signIn: signsIn
            default: true
            }
        }
    }

    /// The rows for `steps`, in ladder order. While `running`, the first step without a result is
    /// the one being checked; the rest haven't been reached. `tailnet` is the finished report's;
    /// until there is one, the address decides.
    public static func rows(
        steps: [ConnectionCheck.Step], results: [ConnectionCheck.StepResult], running: Bool,
        context: Problem.Context, tailnet: Bool? = nil
    ) -> [ProblemCheckRow] {
        let tailnet = tailnet ?? context.isTailnet
        var waiting = running
        return steps.map { step in
            let outcome = results.first { $0.step == step }?.outcome
            let state: ProblemCheckRow.State
            var problem: Problem?
            switch outcome {
            case .ok?: state = .passed
            case .failed(let failure)?:
                state = .failed
                problem = failure
            case .skipped?: state = .notReached
            case nil:
                state = waiting ? .checking : .notReached
                waiting = false
            }
            return ProblemCheckRow(
                step: step, state: state, label: label(step, problem: problem, place: context.place, tailnet: tailnet),
                value: value(step, state: state, problem: problem, context: context))
        }
    }

    /// The rows a problem implies before any check has run: the steps before the one its id
    /// names passed, that one failed, the rest weren't reached. Nil when the problem isn't one
    /// a step of the ladder finds. A 4513 close passed every step and failed the gateway after
    /// them, so its rows end with Gateway and its sign-in reads "Yes".
    public static func rows(
        implying problem: Problem, steps: [ConnectionCheck.Step], context: Problem.Context
    ) -> [ProblemCheckRow]? {
        let gatewayDown = step(for: problem) == .gateway
        let steps = gatewayDown && !steps.isEmpty ? steps + [.gateway] : steps
        guard let failed = step(for: problem), steps.contains(failed) else { return nil }
        var results: [ConnectionCheck.StepResult] = []
        for step in steps {
            if step == failed {
                results.append(.init(step: step, outcome: .failed(problem)))
                break
            }
            results.append(.init(step: step, outcome: .ok))
        }
        let rows = rows(steps: steps, results: results, running: false, context: context, tailnet: context.isTailnet)
        guard gatewayDown else { return rows }
        return rows.map { row in
            row.step == .signIn
                ? ProblemCheckRow(step: row.step, state: row.state, label: row.label, value: String(localized: "Yes"))
                : row
        }
    }

    /// The ladder step a problem's id belongs to, or nil for one no step finds.
    public static func step(for problem: Problem) -> ConnectionCheck.Step? {
        switch problem.id {
        case "conn.offline", "conn.mobileData", "conn.wifi", "conn.localNetwork": .network
        case "conn.dns": .nameLookup
        case "conn.refused", "conn.unreachableHost", "conn.timeout": .connect
        case "conn.tls", "conn.insecure": .tls
        case "conn.badResponse", "conn.notHermes", "conn.proxyError", "conn.tooOld", "conn.versionGap", "bot.notHermes": .answer
        case "key.rejected", "key.missing", "bot.refused", "bot.close4401", "bot.tokenWithheld": .signIn
        case "bot.close4513": .gateway
        default: nil
        }
    }

    static func label(_ step: ConnectionCheck.Step, problem: Problem?, place: Problem.Context.Place, tailnet: Bool) -> String {
        switch step {
        case .network: String(localized: "Internet")
        case .nameLookup: tailnet ? String(localized: "Tailscale name lookup") : String(localized: "Name lookup")
        case .connect: String(localized: "Reaching the computer")
        case .tls: String(localized: "Secure connection")
        case .answer: String(localized: "Hermes answered")
        // A refused key names the key; otherwise the step reads as the sign-in it is.
        case .signIn: problem?.family == .key && place == .gateway ? String(localized: "Key") : String(localized: "Signed in")
        case .gateway: String(localized: "Gateway")
        }
    }

    static func value(_ step: ConnectionCheck.Step, state: ProblemCheckRow.State, problem: Problem?, context: Problem.Context) -> String? {
        switch state {
        case .checking, .notReached: return nil
        case .passed:
            switch step {
            case .connect: return context.port.map { String(localized: "Port \(String($0))") }
            case .answer: return context.version.map { String(localized: "Hermes \($0)") }
            default: return nil
            }
        case .failed:
            guard let problem else { return String(localized: "Failed") }
            return failedValue(problem)
        }
    }

    /// The word for a failed step, from the cause the step found.
    static func failedValue(_ problem: Problem) -> String {
        switch problem.id {
        case "conn.offline": String(localized: "Offline")
        case "conn.mobileData", "conn.wifi": String(localized: "Off")
        case "conn.localNetwork": String(localized: "Not allowed")
        case "conn.dns": String(localized: "No answer")
        case "conn.refused": String(localized: "Refused")
        case "conn.unreachableHost": String(localized: "No route")
        case "conn.timeout": String(localized: "Timed out")
        case "conn.tls": problem.status == nil ? String(localized: "Failed") : String(localized: "Not trusted")
        case "conn.insecure": String(localized: "Needs HTTPS")
        case "conn.badResponse", "conn.notHermes", "bot.notHermes": String(localized: "Not Hermes")
        case "conn.tooOld", "conn.versionGap": String(localized: "Too old")
        case "key.missing": String(localized: "No key")
        case "bot.signInMissing": String(localized: "None saved")
        case "key.rejected", "bot.refused", "bot.close4401", "bot.tokenWithheld": String(localized: "Not accepted")
        case "bot.close4513": GatewayUnavailable.checkValue(problem.closeReason)
        default: String(localized: "Failed")
        }
    }
}

// MARK: - How a problem looks

extension Problem {
    /// The colour and weight a problem gets in the error views (`docs/errors.md` §2.3).
    public enum Emphasis: Sendable, Equatable {
        /// Broken: danger red.
        case error
        /// Degraded or settling by itself: caution yellow. Something still works.
        case caution
        /// Waiting for the person: warning orange, with the fix as its action.
        case needsYou
        /// Hermes declined: quiet grey.
        case refusal
    }

    public var emphasis: Emphasis {
        if tone == .refusal { return .refusal }
        if status != nil, tone == .error { return .needsYou }
        if tone == .warning || fallback != nil { return .caution }
        return .error
    }

    /// The SF Symbol for the problem's tile or glyph.
    public var symbol: String {
        // The gateway and origin cards have their own glyphs (`docs/errors.md` §7.5).
        switch id {
        case "bot.close4513": return "power"
        case "bot.gatewayStarting": return "clock"
        case "bot.close4403": return "lock.shield.fill"
        default: break
        }
        switch emphasis {
        case .refusal: return "hand.raised"
        case .caution: return "exclamationmark.triangle.fill"
        case .needsYou:
            if family == .key || family == .access { return "key.fill" }
            return family == .connection ? "network" : "exclamationmark.triangle.fill"
        case .error:
            return family == .connection ? "network.slash" : "exclamationmark.triangle.fill"
        }
    }

    /// The buttons as the views lay them out (`docs/errors.md` §2.2): the fixing action is the
    /// primary one, drawn last; Copy Details lives in the Details row instead.
    public var buttons: (secondary: [Action], primary: Action?) {
        let shown = actions.filter { $0 != .copyDetails }
        guard let primary = shown.first else { return ([], nil) }
        return (Array(shown.dropFirst()), primary)
    }

    /// Whether Check Again is one of the problem's actions, so the views run the checks again.
    public var checksAgain: Bool {
        actions.contains(.checkAgain)
    }
}
