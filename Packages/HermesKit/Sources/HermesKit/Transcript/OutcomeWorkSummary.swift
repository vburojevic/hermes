import Foundation
import HermesPush

/// Outcome-first ranking for a collapsed assistant turn's work (`docs/chat.md` §1, §4a;
/// `blocks/polish-continuity.elyx#outcomeFirstCollapsed`, `#outcomeCompactReviewCard`,
/// `#neutralRefusalBlock`).
///
/// When an approval or request, failures, refusals, verified file changes, helpers, and routine
/// steps compete in one turn, they resolve in strict outcome priority:
/// 1. One full reviewable decision first (or compact `Review` whenever full command text cannot
///    be guaranteed visible inline, never pairing Allow with a truncated or missing command).
/// 2. Failures (`danger`), neutral refusals (`hand.raised`, never red), and verified file changes
///    (`N files changed · Review` from `TurnChanges`) second.
/// 3. Compact single-line count for finished helpers and routine successful steps third, one tap
///    away.
public struct OutcomeWorkSummary: Sendable, Equatable {
    /// Strict outcome-first rank tiers (lower value renders higher).
    public enum Priority: Int, Comparable, Sendable, Hashable {
        case decision = 1
        case outcome = 2
        case routine = 3

        public static func < (lhs: Self, rhs: Self) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    /// Semantic surface tone. Refusals stay `.neutral` and never use `.danger`.
    public enum Tone: Sendable, Hashable {
        case warning
        case danger
        case neutral
    }

    /// How the caller establishes that a decision's decoded text renders whole without truncation
    /// before inline Allow may be offered (`docs/chat.md` §1).
    ///
    /// A character count alone can reject oversized text early, but cannot prove that an unbroken
    /// line will not wrap past a line limit in a narrow or Dynamic Type column. Unknown layout fit
    /// therefore defaults to compact `Review`.
    public enum InlineFit: Sendable, Hashable {
        public static let defaultMaxCharacters = 200
        public static let defaultMaxLines = 4

        /// Layout fit has not been verified for this render pass; defaults safely to compact `Review`.
        case unverified
        /// Cramped column or accessibility text size where inline Allow is always withheld.
        case compactOnly
        /// The view measured `decodedText` in the active layout and confirmed whether it renders
        /// completely without truncation (and optional `wrappedLineCount` within `maxLines`).
        case confirmedLayout(
            decodedText: String,
            fitsWithoutTruncation: Bool,
            wrappedLineCount: Int? = nil,
            maxCharacters: Int = defaultMaxCharacters,
            maxLines: Int = defaultMaxLines
        )
        /// The inline card guarantees untruncated rendering with no line limit or clipping,
        /// bounded only by early character and explicit-line caps so long scripts still open Review.
        case untruncatedPresentation(
            maxCharacters: Int = defaultMaxCharacters,
            maxLines: Int = defaultMaxLines
        )

        func evaluate(_ visibleText: String) -> Decision.Presentation {
            let trimmed = visibleText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .compactReview(.missingCommand) }
            let explicitLines = trimmed.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count

            switch self {
            case .compactOnly:
                return .compactReview(.layoutConstrained)

            case .unverified:
                if trimmed.count > Self.defaultMaxCharacters || explicitLines > Self.defaultMaxLines {
                    return .compactReview(.commandTooLong)
                }
                return .compactReview(.unverifiedLayoutFit)

            case .confirmedLayout(let decodedText, let fitsWithoutTruncation, let wrappedLineCount, let maxCharacters, let maxLines):
                guard maxCharacters > 0, maxLines > 0 else {
                    return .compactReview(.layoutConstrained)
                }
                if trimmed.count > maxCharacters || explicitLines > maxLines {
                    return .compactReview(.commandTooLong)
                }
                guard decodedText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed else {
                    return .compactReview(.unverifiedLayoutFit)
                }
                if !fitsWithoutTruncation {
                    return .compactReview(.commandTooLong)
                }
                if let wrappedLineCount {
                    guard wrappedLineCount > 0 else { return .compactReview(.unverifiedLayoutFit) }
                    guard wrappedLineCount <= maxLines else { return .compactReview(.commandTooLong) }
                }
                return .inlineFull

            case .untruncatedPresentation(let maxCharacters, let maxLines):
                guard maxCharacters > 0, maxLines > 0 else {
                    return .compactReview(.layoutConstrained)
                }
                if trimmed.count <= maxCharacters && explicitLines <= maxLines {
                    return .inlineFull
                }
                return .compactReview(.commandTooLong)
            }
        }
    }

    /// Priority 1: at most one pending decision requiring the person's action.
    public struct Decision: Sendable, Hashable, Identifiable {
        public enum Presentation: Sendable, Hashable {
            /// Full decoded command or prompt is guaranteed visible without truncation.
            case inlineFull
            /// Full text cannot be confirmed visible inline or policy forbids quick-allow (`outcomeCompactReviewCard`).
            case compactReview(CompactReviewReason)
        }

        public enum CompactReviewReason: Sendable, Hashable {
            case commandTooLong
            case unverifiedLayoutFit
            case missingCommand
            case noOneTimeChoice
            case flaggedSafetyCheck
            case paymentConfirmation
            case layoutConstrained
            case interactiveRequest
        }

        public var item: WaitingItem
        /// Exact request identifier to answer by id, never "whatever is pending now".
        public var requestID: String?
        /// 1-based position within all pending items for this turn.
        public var position: Int
        public var total: Int
        public var presentation: Presentation
        public var headline: String
        /// Full `VisibleText`-decoded text for inspection; nil when missing/blank or for secret requests.
        public var fullCommandText: String?
        /// Non-nil only when `presentation == .inlineFull`, guaranteeing no truncated command pairs with Allow.
        public var inlineCommandText: String?
        public var primaryActionTitle: String
        public var compactSubtitle: String?
        public var symbol: String

        public var id: String { item.id }
        public var tone: Tone { .warning }

        /// True only for an unflagged, non-payment approval that offers `.once` and whose full
        /// nonblank decoded text is confirmed visible inline without truncation.
        public var allowsInlineApproval: Bool {
            guard case .approval(let approval) = item,
                  presentation == .inlineFull,
                  !approval.smartDenied,
                  !approval.isPaymentFill,
                  approval.choices.contains(.once),
                  let inlineCommandText, !inlineCommandText.isEmpty
            else { return false }
            return true
        }

        /// True whenever the decision must open the full review surface rather than inline Allow.
        public var requiresCompactReview: Bool {
            presentation != .inlineFull
        }
    }

    /// Priority 2: a real tool, helper, edit, or turn failure (`danger` styling).
    public struct Failure: Sendable, Hashable, Identifiable {
        public enum Source: Sendable, Hashable {
            case helper(id: String)
            case tool(id: String, name: String)
            case fileEdit(path: String)
            case turn(id: String)
        }

        public var id: String
        public var source: Source
        public var title: String
        public var detail: String
        public var exitCode: Int?
        public var tone: Tone { .danger }
        public var symbol: String { "exclamationmark.circle.fill" }

        public init(id: String, source: Source, title: String, detail: String, exitCode: Int? = nil) {
            self.id = id
            self.source = source
            self.title = title
            self.detail = detail
            self.exitCode = exitCode
        }
    }

    /// Priority 2: a neutral refusal in Hermes's own words (`neutralRefusalBlock`, never red).
    public struct Refusal: Sendable, Hashable, Identifiable {
        public var id: String
        public var title: String
        public var message: String
        public var tone: Tone { .neutral }
        public var symbol: String { "hand.raised" }

        public init(
            id: String,
            title: String = String(localized: "Hermes didn't run that step"),
            message: String
        ) {
            self.id = id
            self.title = title
            self.message = VisibleText.of(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// Priority 2: verified net file changes derived from `TurnChanges`.
    public struct FileChanges: Sendable, Hashable {
        public var fileCount: Int
        public var addedLines: Int
        public var removedLines: Int
        public var failedEditCount: Int
        /// e.g. "2 files changed · +84 −12".
        public var title: String
        /// e.g. "2 files changed · Review".
        public var reviewTitle: String
        public var fileNames: [String]
        /// e.g. "ComposerView.swift, FollowUpComposer.swift".
        public var subtitle: String
        public var actionTitle: String
        public var turnChanges: TurnChanges
        public var tone: Tone { .neutral }
        public var symbol: String { "doc.text" }
    }

    /// Priority 3: single-line expandable count for finished helpers and routine steps.
    public struct RoutineSummary: Sendable, Hashable {
        public var finishedHelpersCount: Int
        public var runningHelpersCount: Int
        public var routineStepsCount: Int
        public var durationSeconds: TimeInterval?
        public var formattedDuration: String?
        /// e.g. "3 helpers done · 5 steps · 42s".
        public var line: String
        public var isExpandable: Bool
        public var tone: Tone { .neutral }
        public var symbol: String { "sparkle" }
    }

    /// Unified ordered entry for collapsed work rendering.
    public enum Entry: Sendable, Hashable, Identifiable {
        case decision(Decision)
        case failure(Failure)
        case refusal(Refusal)
        case fileChanges(FileChanges)
        case routine(RoutineSummary)

        public var priority: Priority {
            switch self {
            case .decision: .decision
            case .failure, .refusal, .fileChanges: .outcome
            case .routine: .routine
            }
        }

        public var tone: Tone {
            switch self {
            case .decision(let decision): decision.tone
            case .failure(let failure): failure.tone
            case .refusal(let refusal): refusal.tone
            case .fileChanges(let changes): changes.tone
            case .routine(let routine): routine.tone
            }
        }

        public var id: String {
            switch self {
            case .decision(let decision): "decision:\(decision.id)"
            case .failure(let failure): "failure:\(failure.id)"
            case .refusal(let refusal): "refusal:\(refusal.id)"
            case .fileChanges: "changes"
            case .routine: "routine"
            }
        }
    }

    /// How a finished tool step is classified for outcome ranking.
    public enum StepOutcome: Sendable, Hashable {
        case routine
        case failure(exitCode: Int?, detail: String)
        case refusal(message: String)
    }

    public var decision: Decision?
    public var failures: [Failure]
    public var refusals: [Refusal]
    public var fileChanges: FileChanges?
    public var routine: RoutineSummary?
    /// Strictly ordered by outcome priority: decision -> failures -> refusals -> verified file changes -> routine summary.
    public var entries: [Entry]

    public var isEmpty: Bool { entries.isEmpty }

    public init(
        decision: Decision? = nil,
        failures: [Failure] = [],
        refusals: [Refusal] = [],
        fileChanges: FileChanges? = nil,
        routine: RoutineSummary? = nil
    ) {
        self.decision = decision
        self.failures = failures
        self.refusals = refusals
        self.fileChanges = fileChanges
        self.routine = routine
        var ordered: [Entry] = []
        if let decision { ordered.append(.decision(decision)) }
        ordered.append(contentsOf: failures.map(Entry.failure))
        ordered.append(contentsOf: refusals.map(Entry.refusal))
        if let fileChanges { ordered.append(.fileChanges(fileChanges)) }
        if let routine { ordered.append(.routine(routine)) }
        self.entries = ordered
    }

    /// Resolves collapsed work for `turn` into strict outcome-first order.
    public static func resolve(
        turn: AssistantTurn,
        waitingItems: [WaitingItem] = [],
        helpers: [Helper] = [],
        changes: TurnChanges? = nil,
        refusals explicitRefusals: [Refusal] = [],
        selectedWaitingID: String? = nil,
        inlineFit: InlineFit = .unverified,
        now: Date? = nil
    ) -> OutcomeWorkSummary {
        let decision = resolveDecision(
            waitingItems: waitingItems,
            selectedID: selectedWaitingID,
            inlineFit: inlineFit
        )

        var failures: [Failure] = []
        var refusals = explicitRefusals
        var seenRefusalMessages = Set(explicitRefusals.map(\.message))
        var accountedEditFailures: [(path: String, failure: String)] = []
        var seenHelperIDs: Set<String> = []
        var finishedHelpersCount = 0
        var runningHelpersCount = 0
        var routineStepsCount = 0

        // Helpers passed from HelperTracker first (richer failure details and statuses).
        for helper in helpers {
            seenHelperIDs.insert(helper.id)
            if helper.status.isLive {
                runningHelpersCount += 1
            } else if helper.status.isFailure {
                let exitCode = extractExitCode(from: helper.failureText)
                let rawReason = helper.failureFirstLine ?? (helper.status == .timeout ? String(localized: "Timed out") : nil)
                if let rawReason, isRefusalText(rawReason, exitCode: exitCode) {
                    appendRefusal(id: "helper:\(helper.id)", message: cleanRefusalBody(rawReason), to: &refusals, seen: &seenRefusalMessages)
                } else {
                    let title = helperFailureTitle(goal: helper.goal, exitCode: exitCode)
                    let detail = rawReason ?? String(localized: "Inspect failure")
                    failures.append(Failure(
                        id: "helper:\(helper.id)",
                        source: .helper(id: helper.id),
                        title: title,
                        detail: VisibleText.of(detail),
                        exitCode: exitCode
                    ))
                }
            } else if helper.status == .completed {
                finishedHelpersCount += 1
            }
        }

        // Subagent steps in the turn not already represented in `helpers`.
        for step in turn.steps {
            guard case .subagent(let agent) = step, !seenHelperIDs.contains(agent.id) else { continue }
            seenHelperIDs.insert(agent.id)
            switch agent.status {
            case .running:
                runningHelpersCount += 1
            case .succeeded:
                finishedHelpersCount += 1
            case .failed:
                let exitCode = extractExitCode(from: agent.summary)
                let reason = firstNonEmptyLine(agent.summary)
                if let reason, isRefusalText(reason, exitCode: exitCode) {
                    appendRefusal(id: "subagent:\(agent.id)", message: cleanRefusalBody(reason), to: &refusals, seen: &seenRefusalMessages)
                } else {
                    let title = helperFailureTitle(goal: agent.goal, exitCode: exitCode)
                    failures.append(Failure(
                        id: "subagent:\(agent.id)",
                        source: .helper(id: agent.id),
                        title: title,
                        detail: reason.map(VisibleText.of) ?? String(localized: "Inspect failure"),
                        exitCode: exitCode
                    ))
                }
            }
        }

        let hasAnyHelpers = !seenHelperIDs.isEmpty

        // Tool steps: classify structured declines, failures, and routine steps across all finished tools.
        for step in turn.steps {
            guard case .tool(let tool) = step, tool.status != .running else { continue }
            switch classifyToolOutcome(tool) {
            case .refusal(let message):
                appendRefusal(id: "tool:\(tool.id)", message: message, to: &refusals, seen: &seenRefusalMessages)
                recordAccountedEditFailures(for: tool, into: &accountedEditFailures)
            case .failure(let exitCode, let detail):
                let source: Failure.Source
                let title: String
                if TurnFileEdits.edits(tool), let filePath = tool.filePath {
                    source = .fileEdit(path: filePath)
                    title = String(localized: "\(ProjectPath.lastComponent(filePath)) edit failed")
                } else {
                    source = .tool(id: tool.id, name: tool.name)
                    title = toolFailureTitle(tool, exitCode: exitCode)
                }
                failures.append(Failure(
                    id: "tool:\(tool.id)",
                    source: source,
                    title: title,
                    detail: detail,
                    exitCode: exitCode
                ))
                recordAccountedEditFailures(for: tool, into: &accountedEditFailures)
            case .routine:
                if hasAnyHelpers && tool.name == "delegate_task" { continue }
                routineStepsCount += 1
            }
        }

        // Reconcile TurnChanges failures against already-accounted tool failures AND refusals,
        // preserving independent real failures on the same path.
        let resolvedChanges = changes ?? TurnChanges.of(turn)
        for file in resolvedChanges.files where !file.failures.isEmpty {
            for (index, rawFailure) in file.failures.enumerated() {
                if let match = accountedEditFailures.firstIndex(where: {
                    $0.failure == rawFailure && TurnChangesBuilder.same($0.path, file.path)
                }) {
                    accountedEditFailures.remove(at: match)
                    continue
                }
                let trimmed = rawFailure.trimmingCharacters(in: .whitespacesAndNewlines)
                let reason = trimmed.isEmpty ? String(localized: "Edit could not be applied") : trimmed
                let exitCode = extractExitCode(from: trimmed)
                if !trimmed.isEmpty, isRefusalText(trimmed, exitCode: exitCode) {
                    appendRefusal(id: "edit:\(file.path):\(index)", message: cleanRefusalBody(trimmed), to: &refusals, seen: &seenRefusalMessages)
                } else {
                    failures.append(Failure(
                        id: "edit:\(file.path):\(index)",
                        source: .fileEdit(path: file.path),
                        title: String(localized: "\(file.name) edit failed"),
                        detail: VisibleText.of(reason),
                        exitCode: exitCode
                    ))
                }
            }
        }

        let fileChangesSummary: FileChanges? = if resolvedChanges.hasVerifiedChanges,
                                                  let summaryLine = resolvedChanges.verifiedSummaryLine,
                                                  let reviewSummary = resolvedChanges.verifiedReviewSummary {
            FileChanges(
                fileCount: resolvedChanges.changedFiles.count,
                addedLines: resolvedChanges.added,
                removedLines: resolvedChanges.removed,
                failedEditCount: resolvedChanges.failedEdits,
                title: summaryLine,
                reviewTitle: reviewSummary,
                fileNames: resolvedChanges.changedFiles.map(\.name),
                subtitle: resolvedChanges.commaSeparatedNames(),
                actionTitle: String(localized: "Review"),
                turnChanges: resolvedChanges
            )
        } else {
            nil
        }

        // Turn-level warnings that represent safety/policy refusals stay strictly neutral.
        if let warning = turn.warning, !warning.isEmpty {
            for (index, paragraph) in warning.components(separatedBy: "\n\n").enumerated() {
                let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, isRefusalText(trimmed, exitCode: extractExitCode(from: trimmed)) else { continue }
                appendRefusal(id: "warning:\(index)", message: cleanRefusalBody(trimmed), to: &refusals, seen: &seenRefusalMessages)
            }
        }

        // Turn-level failure when no step/helper failure already explains it.
        if case .failed(let message) = turn.state, !turn.lostTrack {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let exitCode = extractExitCode(from: trimmed)
                if isRefusalText(trimmed, exitCode: exitCode) {
                    appendRefusal(id: "turn:\(turn.id)", message: cleanRefusalBody(trimmed), to: &refusals, seen: &seenRefusalMessages)
                } else if failures.isEmpty {
                    failures.append(Failure(
                        id: "turn:\(turn.id)",
                        source: .turn(id: turn.id),
                        title: String(localized: "Reply failed"),
                        detail: VisibleText.of(trimmed),
                        exitCode: exitCode
                    ))
                }
            }
        }

        // Priority 3: compact count for finished helpers and routine steps.
        let duration = resolveDuration(turn: turn, helpers: helpers, now: now)
        let routine: RoutineSummary?
        if let line = WorkLine.collapsedSummary(
            finishedHelpers: finishedHelpersCount,
            runningHelpers: runningHelpersCount,
            routineSteps: routineStepsCount,
            duration: duration
        ) {
            routine = RoutineSummary(
                finishedHelpersCount: finishedHelpersCount,
                runningHelpersCount: runningHelpersCount,
                routineStepsCount: routineStepsCount,
                durationSeconds: duration,
                formattedDuration: duration.map { WorkLine.tabularDuration($0, style: .compact) },
                line: line,
                isExpandable: !turn.steps.isEmpty || !turn.plan.isEmpty || hasAnyHelpers
            )
        } else if !turn.reasoningText.isEmpty {
            let formatted = duration.map { WorkLine.tabularDuration($0, style: .compact) }
            let line = formatted.map { String(localized: "Thought for \($0)") } ?? String(localized: "Thoughts")
            routine = RoutineSummary(
                finishedHelpersCount: 0,
                runningHelpersCount: 0,
                routineStepsCount: 0,
                durationSeconds: duration,
                formattedDuration: formatted,
                line: line,
                isExpandable: true
            )
        } else {
            routine = nil
        }

        return OutcomeWorkSummary(
            decision: decision,
            failures: failures,
            refusals: refusals,
            fileChanges: fileChangesSummary,
            routine: routine
        )
    }

    // MARK: - Classification

    /// Classifies a finished tool step into routine success, neutral refusal, or real failure (`danger`).
    ///
    /// Evaluates result payloads only (never input previews in `tool.preview`), reuses `WebStep`
    /// for browser/vault declines, catches explicit structured refusals even when wire heuristics
    /// marked the step `.succeeded`, and extracts exit-code evidence before matching refusal prose.
    public static func classifyToolOutcome(_ tool: ToolActivity) -> StepOutcome {
        guard tool.status != .running else { return .routine }
        let resultTexts = [tool.output, tool.result].compactMap { raw -> String? in
            guard let raw else { return nil }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }

        // 1. Browser & Passwords steps carry their own safe declined/failure wording (`WebStep`).
        if let webStep = WebStep.describe(
            name: tool.name,
            arguments: tool.arguments,
            result: resultTexts.first,
            isRunning: false
        ) {
            if webStep.declined {
                return .refusal(message: VisibleText.of(webStep.failure ?? webStep.title))
            }
            if let failure = webStep.failure {
                return .failure(exitCode: nil, detail: VisibleText.of(failure))
            }
        }

        // 2. Explicit structured refusal payloads and BLOCKED prefixes apply regardless of `.succeeded`/`.failed`.
        for raw in resultTexts {
            if let message = structuredRefusalMessage(in: raw) {
                return .refusal(message: VisibleText.of(message))
            }
            if isBlockedPrefix(raw) {
                return .refusal(message: VisibleText.of(cleanRefusalBody(raw)))
            }
        }

        // 3. File-edit tools whose payload reports a failure (`success: false` / `error`) even when `.succeeded`.
        if TurnFileEdits.edits(tool), let editError = TurnChangesBuilder.failure(tool) {
            let trimmedError = editError.trimmingCharacters(in: .whitespacesAndNewlines)
            let exitCode = tool.commandOutput?.exitCode ?? resultTexts.lazy.compactMap(extractExitCode).first
            if !trimmedError.isEmpty, isRefusalText(trimmedError, exitCode: exitCode) {
                return .refusal(message: VisibleText.of(cleanRefusalBody(trimmedError)))
            }
            let detail = trimmedError.isEmpty
                ? failureDetail(for: tool, fallback: String(localized: "Edit could not be applied"))
                : trimmedError
            return .failure(exitCode: exitCode, detail: VisibleText.of(detail))
        }

        // 4. Command execution tools with explicit non-zero exit evidence (for example a compiler
        // diagnostic with `exit_code: 1`, which wire heuristics mark `.succeeded`), while preserving
        // expected exit-1 no-match/diff outcomes (such as `grep`, `rg`, `diff`).
        if isCommandTool(tool.name), let exitCode = explicitCommandExitCode(for: tool), exitCode != 0 {
            if isExpectedNoMatchCommandExit(tool: tool, exitCode: exitCode, resultTexts: resultTexts) {
                return .routine
            }
            return .failure(exitCode: exitCode, detail: VisibleText.of(failureDetail(for: tool)))
        }

        guard tool.status == .failed else { return .routine }

        // 5. Failed tools: extract execution evidence first, and inspect result text only (never `tool.preview`).
        let exitCode = tool.commandOutput?.exitCode ?? resultTexts.lazy.compactMap(extractExitCode).first
        for raw in resultTexts {
            let body = extractErrorBody(from: raw) ?? raw
            if isRefusalText(body, exitCode: exitCode) {
                return .refusal(message: VisibleText.of(cleanRefusalBody(body)))
            }
        }

        let detail = failureDetail(for: tool)
        return .failure(exitCode: exitCode, detail: VisibleText.of(detail))
    }

    /// True when `tool` was refused by policy, approval, or safety rather than executed.
    /// Shared with `TurnChanges` so refused file edits never fold into verified changes or edit failures.
    static func isRefusedTool(_ tool: ToolActivity) -> Bool {
        if case .refusal = classifyToolOutcome(tool) { return true }
        return false
    }

    /// True when `text` expresses a safety, guardrail, approval, or policy refusal rather than an
    /// execution/build/test failure. Never classifies non-zero exit failures as refusals unless
    /// explicitly prefixed with `BLOCKED`, and anchors prose matching so echoed file names or
    /// arguments inside error bodies never hide real failures.
    public static func isRefusalText(_ text: String, exitCode: Int? = nil) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if isBlockedPrefix(trimmed) { return true }

        // A command or helper with a non-zero exit code is a real execution failure unless explicitly BLOCKED.
        if let exitCode, exitCode != 0 { return false }

        let lowered = trimmed.lowercased()
        // Model fallback notices are operational warnings, not refusals.
        if lowered.hasPrefix("model fallback:") || lowered.hasPrefix("switched to fallback:") {
            return false
        }
        if refusalStartPrefixes.contains(where: { lowered.hasPrefix($0) }) {
            return true
        }
        if refusalAnchoredHeaders.contains(where: { hasAnchoredRefusalPrefix(lowered, prefix: $0) }) {
            return true
        }
        return matchesAnchoredRefusalSentence(lowered)
    }

    private static func isBlockedPrefix(_ trimmed: String) -> Bool {
        let upper = trimmed.uppercased()
        guard upper.hasPrefix("BLOCKED") else { return false }
        let rest = upper.dropFirst("BLOCKED".count)
        guard let next = rest.first else { return true }
        return next == ":" || next.isWhitespace || next == "-"
    }

    private static let refusalStartPrefixes: [String] = [
        "i can't ",
        "i can\u{2019}t ",
        "i cannot ",
        "sorry, i can't ",
        "sorry, i can\u{2019}t ",
        "sorry, i cannot ",
    ]

    private static let refusalAnchoredHeaders: [String] = [
        "refused:",
        "denied:",
        "policy:",
        "guardrail:",
        "approval denied",
        "user denied",
        "user declined",
        "denied by user",
        "declined by user",
        "command denied",
        "command blocked",
        "action denied",
        "action blocked",
        "request denied",
        "request refused",
        "blocked by policy",
        "blocked by safety",
        "blocked by approval",
        "blocked by guardrail",
        "blocked by hermes",
        "guardrail blocked",
        "guardrail halt",
        "guardrail refused",
        "stopped by guardrail",
        "halted by guardrail",
        "safety refusal",
        "policy refused",
        "policy denied",
        "policy violation",
        "refused by policy",
        "refused by safety",
        "refused by user",
        "refused by hermes",
        "not permitted by policy",
        "hermes didn't run",
        "hermes didn\u{2019}t run",
    ]

    private static func hasAnchoredRefusalPrefix(_ lowered: String, prefix: String) -> Bool {
        guard lowered.hasPrefix(prefix) else { return false }
        if prefix.hasSuffix(":") { return true }
        let rest = lowered.dropFirst(prefix.count)
        guard let first = rest.first else { return true }
        if first == "." {
            // A dot followed by a letter or digit is a file extension (e.g. "approval denied.md"),
            // never a sentence terminator.
            if let afterDot = rest.dropFirst().first, afterDot.isLetter || afterDot.isNumber {
                return false
            }
            return true
        }
        return first.isWhitespace || ":!,;\u{2014}\u{2013}-(".contains(first)
    }

    private static func matchesAnchoredRefusalSentence(_ lowered: String) -> Bool {
        let determiners = ["the ", "this ", "that "]
        let subjects = ["command ", "action ", "request ", "step ", "edit ", "tool "]
        let predicates = [
            "was blocked by ",
            "is blocked by ",
            "was denied by ",
            "is denied by ",
            "was refused by ",
            "is refused by ",
            "was declined by ",
            "is declined by ",
            "was stopped by guardrail",
            "was halted by guardrail",
            "is not permitted by policy",
            "triggered a guardrail",
        ]
        for determiner in determiners where lowered.hasPrefix(determiner) {
            let afterDeterminer = lowered.dropFirst(determiner.count)
            for subject in subjects where afterDeterminer.hasPrefix(subject) {
                let rest = afterDeterminer.dropFirst(subject.count)
                if predicates.contains(where: { rest.hasPrefix($0) }) {
                    return true
                }
            }
        }
        return false
    }

    private static func isCommandTool(_ name: String) -> Bool {
        ["terminal", "execute_code", "read_terminal", "process_manage"].contains(name)
    }

    private static func explicitCommandExitCode(for tool: ToolActivity) -> Int? {
        if let code = tool.commandOutput?.exitCode { return code }
        for raw in [tool.output, tool.result].compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("{"), let json = ToolDisplayCache.json(trimmed) else { continue }
            if let code = json["exit_code"]?.truncatedIntValue ?? json["returncode"]?.truncatedIntValue {
                return code
            }
        }
        return nil
    }

    private static func isExpectedNoMatchCommandExit(
        tool: ToolActivity,
        exitCode: Int,
        resultTexts: [String]
    ) -> Bool {
        guard tool.name == "terminal", exitCode == 1 else { return false }

        // Any explicit JSON error/failure marker overrides no-match treatment.
        for raw in resultTexts {
            guard raw.hasPrefix("{"), let json = ToolDisplayCache.json(raw) else { continue }
            if let error = json["error"]?.stringValue, !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return false
            }
            if json["success"]?.boolValue == false || json["status"]?.stringValue?.lowercased() == "error" {
                return false
            }
        }

        // Only allow exit-1 no-match attribution when the command is a standalone search/diff
        // invocation or a simple pipeline fed by pure read/inspection commands. Ambiguous
        // short-circuit chains (`&&`, `||`), multi-statement lists (`;`, newlines), subshells,
        // or pipelines fed by build/test commands remain failures so earlier failures are never hidden.
        let rawCommand = tool.arguments?["command"]?.stringValue ?? tool.preview ?? ""
        guard let stages = simplePipelineStages(in: rawCommand), let finalStage = stages.last else {
            return false
        }
        for upstream in stages.dropLast() {
            guard let upstreamTokens = commandTokens(from: upstream),
                  isPureReadPipelineStage(executable: upstreamTokens.executable, args: upstreamTokens.args) else {
                return false
            }
        }
        guard let (executable, args) = commandTokens(from: finalStage) else { return false }

        enum NoMatchKind { case search, diff }
        let kind: NoMatchKind?
        if ["grep", "egrep", "fgrep", "rg", "ag", "ack"].contains(executable) {
            kind = .search
        } else if ["diff", "cmp"].contains(executable) {
            kind = .diff
        } else if executable == "git", let (subcommand, subArgs) = gitSubcommand(from: args) {
            if subcommand == "grep" {
                kind = .search
            } else if subcommand == "diff", subArgs.contains(where: { $0 == "--quiet" || $0 == "--exit-code" }) {
                kind = .diff
            } else {
                kind = nil
            }
        } else {
            kind = nil
        }
        guard let kind else { return false }

        let outputText = commandOutputText(for: tool, resultTexts: resultTexts)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let loweredOutput = outputText.lowercased()
        let diagnosticMarkers = [
            "no such file or directory",
            "permission denied",
            "invalid option",
            "unrecognized option",
            "command not found",
            "fatal:",
            "error:",
        ]
        if diagnosticMarkers.contains(where: { loweredOutput.contains($0) }) {
            return false
        }

        switch kind {
        case .search:
            // Search commands exit 1 on no matches with empty output (or a plain "no matches" line);
            // non-empty arbitrary output (such as test/build failure text) is never a benign no-match.
            return outputText.isEmpty || loweredOutput == "no matches" || loweredOutput == "no matches found"
        case .diff:
            return true
        }
    }

    /// Splits a single simple pipeline (`a | b | c`) into trimmed stages, returning `nil` if the
    /// command contains any short-circuit (`&&`, `||`), multi-statement (`;`, newline), background
    /// (`&` outside redirections), or compound grouping (`(`, `)`, `{`, `}`) syntax.
    private static func simplePipelineStages(in command: String) -> [String]? {
        var inSingle = false
        var inDouble = false
        var escaped = false
        var stages: [String] = []
        var segmentStart = command.startIndex
        var i = command.startIndex

        while i < command.endIndex {
            let ch = command[i]
            if escaped {
                escaped = false
            } else if ch == "\\" && !inSingle {
                escaped = true
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if !inSingle && !inDouble {
                let next = command.index(after: i)
                if ch == ";" || ch == "\n" || ch == "(" || ch == ")" || ch == "{" || ch == "}" {
                    return nil
                }
                if ch == "&" {
                    let prevIsRedirect = i > command.startIndex && (command[command.index(before: i)] == ">" || command[command.index(before: i)] == "<")
                    let nextIsRedirect = next < command.endIndex && command[next] == ">"
                    if !prevIsRedirect && !nextIsRedirect {
                        return nil
                    }
                }
                if ch == "|" {
                    if next < command.endIndex && command[next] == "|" {
                        return nil
                    }
                    let piece = command[segmentStart..<i].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !piece.isEmpty else { return nil }
                    stages.append(piece)
                    segmentStart = next
                    i = next
                    continue
                }
            }
            i = command.index(after: i)
        }
        guard !inSingle, !inDouble else { return nil }
        let tail = command[segmentStart..<command.endIndex].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tail.isEmpty else { return nil }
        stages.append(tail)
        return stages
    }

    private static func isPureReadPipelineStage(executable: String, args: [String]) -> Bool {
        if ["cat", "head", "tail", "sort", "uniq", "wc", "cut", "tr", "sed", "awk", "ls", "find", "echo", "printf"].contains(executable) {
            return true
        }
        if executable == "git", let (subcommand, _) = gitSubcommand(from: args) {
            return ["log", "show", "status", "diff", "ls-files", "branch", "tag"].contains(subcommand)
        }
        return false
    }

    private static func commandTokens(from segment: String) -> (executable: String, args: [String])? {
        let tokens = splitShellTokens(segment)
        var index = 0
        let wrappers: Set<String> = ["env", "time", "command", "nohup"]
        while index < tokens.count {
            let token = tokens[index]
            let lowered = token.lowercased()
            if wrappers.contains(lowered) {
                index += 1
                continue
            }
            if isEnvAssignment(token) {
                index += 1
                continue
            }
            break
        }
        guard index < tokens.count else { return nil }
        let rawExecutable = tokens[index]
        let executable = rawExecutable.split(separator: "/").last.map(String.init)?.lowercased() ?? rawExecutable.lowercased()
        guard !executable.isEmpty else { return nil }
        return (executable, Array(tokens[(index + 1)...]))
    }

    private static func splitShellTokens(_ segment: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inSingle = false
        var inDouble = false
        var escaped = false
        for ch in segment {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" && !inSingle {
                escaped = true
            } else if ch == "'" && !inDouble {
                inSingle.toggle()
            } else if ch == "\"" && !inSingle {
                inDouble.toggle()
            } else if !inSingle && !inDouble && ch.isWhitespace {
                if !current.isEmpty {
                    tokens.append(current)
                    current.removeAll(keepingCapacity: true)
                }
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func isEnvAssignment(_ token: String) -> Bool {
        guard let eq = token.firstIndex(of: "="), eq > token.startIndex else { return false }
        let name = token[..<eq]
        guard let first = name.first, first.isLetter || first == "_" else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    private static func gitSubcommand(from args: [String]) -> (String, [String])? {
        let valueTakingFlags: Set<String> = ["-C", "-c", "--git-dir", "--work-tree", "--namespace", "--super-prefix"]
        var index = 0
        while index < args.count {
            let arg = args[index]
            if valueTakingFlags.contains(arg) {
                index += 2
                continue
            }
            if arg.hasPrefix("-") {
                index += 1
                continue
            }
            return (arg.lowercased(), Array(args[(index + 1)...]))
        }
        return nil
    }

    private static func commandOutputText(for tool: ToolActivity, resultTexts: [String]) -> String {
        for raw in resultTexts {
            guard raw.hasPrefix("{"), let json = ToolDisplayCache.json(raw) else { continue }
            var parts: [String] = []
            if let out = json["output"]?.stringValue ?? json["stdout"]?.stringValue, !out.isEmpty {
                parts.append(out)
            }
            if let err = json["stderr"]?.stringValue, !err.isEmpty {
                parts.append(err)
            }
            if !parts.isEmpty { return parts.joined(separator: "\n") }
            return ""
        }
        return tool.commandOutput?.text ?? resultTexts.first ?? ""
    }

    private static func structuredRefusalMessage(in text: String) -> String? {
        guard text.hasPrefix("{"), let json = ToolDisplayCache.json(text) else { return nil }
        let status = json["status"]?.stringValue?.lowercased()
        let code = (json["code"]?.stringValue ?? json["error_type"]?.stringValue)?.lowercased()
        let errorText = json["error"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFlagged = json["refused"]?.boolValue == true
            || json["blocked"]?.boolValue == true
            || json["denied"]?.boolValue == true
            || (status.map { ["refused", "blocked", "denied", "declined", "policy_denied"].contains($0) } ?? false)
            || (code.map { ["refused", "blocked", "denied", "approval_denied", "policy_denied", "guardrail_blocked", "safety_refusal"].contains($0) } ?? false)
            || (errorText.map(isBlockedPrefix) ?? false)
        guard isFlagged else { return nil }
        let message = json["reason"]?.stringValue
            ?? json["message"]?.stringValue
            ?? errorText
            ?? String(localized: "Hermes didn't run that step.")
        return cleanRefusalBody(message)
    }

    private static func extractErrorBody(from raw: String) -> String? {
        guard raw.hasPrefix("{"), let json = ToolDisplayCache.json(raw) else { return nil }
        return json["reason"]?.stringValue ?? json["error"]?.stringValue ?? json["message"]?.stringValue
    }

    private static func cleanRefusalBody(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.uppercased().hasPrefix("BLOCKED:") {
            let body = trimmed.dropFirst("BLOCKED:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            return body.isEmpty ? trimmed : body
        }
        return trimmed
    }

    // MARK: - Helpers

    private static func recordAccountedEditFailures(
        for tool: ToolActivity,
        into accounted: inout [(path: String, failure: String)]
    ) {
        guard TurnFileEdits.edits(tool), let rawFailure = TurnChangesBuilder.failure(tool) else { return }
        for path in TurnChangesBuilder.paths(tool) {
            accounted.append((path: path, failure: rawFailure))
        }
    }

    private static func resolveDecision(
        waitingItems: [WaitingItem],
        selectedID: String?,
        inlineFit: InlineFit
    ) -> Decision? {
        guard let shown = WaitingItem.shown(waitingItems, selected: selectedID) else { return nil }
        let position = shown.index + 1
        let total = waitingItems.count

        switch shown.item {
        case .approval(let approval):
            let visible: String?
            if approval.isMemorySave {
                let trimmed = approval.memoryText.trimmingCharacters(in: .whitespacesAndNewlines)
                visible = trimmed.isEmpty ? nil : VisibleText.of(trimmed)
            } else {
                // Command approvals require a real nonblank command; never substitute description or fallback copy.
                let trimmed = approval.command?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                visible = trimmed.isEmpty ? nil : VisibleText.of(trimmed)
            }

            let presentation: Decision.Presentation
            if approval.smartDenied {
                presentation = .compactReview(.flaggedSafetyCheck)
            } else if approval.isPaymentFill {
                presentation = .compactReview(.paymentConfirmation)
            } else if let visible {
                if !approval.choices.contains(.once) {
                    presentation = .compactReview(.noOneTimeChoice)
                } else {
                    presentation = inlineFit.evaluate(visible)
                }
            } else {
                presentation = .compactReview(.missingCommand)
            }

            let isInline = presentation == .inlineFull
            let headline: String = if approval.isMemorySave {
                isInline
                    ? String(localized: "Save to memory? · \(position) of \(total)")
                    : String(localized: "Save to memory? (\(position) of \(total))")
            } else {
                isInline
                    ? String(localized: "Approval needed · \(position) of \(total)")
                    : String(localized: "Approval needed (\(position) of \(total))")
            }
            let primaryActionTitle: String = if !isInline {
                String(localized: "Review")
            } else if approval.isMemorySave {
                String(localized: "Save")
            } else {
                String(localized: "Allow Once")
            }
            let compactSubtitle: String? = switch presentation {
            case .inlineFull:
                nil
            case .compactReview(.flaggedSafetyCheck):
                String(localized: "Flagged by Hermes's safety check. Open to inspect before allowing.")
            case .compactReview(.paymentConfirmation):
                String(localized: "Open to review card details before allowing.")
            case .compactReview(.missingCommand):
                approval.isMemorySave
                    ? String(localized: "Open to inspect memory before saving")
                    : String(localized: "Open to inspect full details before allowing")
            case .compactReview(.noOneTimeChoice):
                approval.isMemorySave
                    ? String(localized: "Open to respond to this memory request")
                    : String(localized: "Open to review available approval choices")
            case .compactReview:
                approval.isMemorySave
                    ? String(localized: "Open to inspect full memory before saving")
                    : String(localized: "Open to inspect full command before allowing")
            }
            let symbol = approval.isMemorySave ? "brain" : approval.smartDenied ? "exclamationmark.shield" : "hand.raised.fill"

            return Decision(
                item: shown.item,
                requestID: approval.requestID ?? approval.gatewayRequestID,
                position: position,
                total: total,
                presentation: presentation,
                headline: headline,
                fullCommandText: visible,
                inlineCommandText: isInline ? visible : nil,
                primaryActionTitle: primaryActionTitle,
                compactSubtitle: compactSubtitle,
                symbol: symbol
            )

        case .request(let request):
            let symbol: String = switch request.kind {
            case .clarify, .choose: "questionmark.circle.fill"
            case .secret, .sudo, .vaultUnlock, .vaultSaveLogin, .vaultCode: "key.fill"
            case .connection: "link"
            }

            if request.kind.carriesSecret {
                return Decision(
                    item: shown.item,
                    requestID: request.id,
                    position: position,
                    total: total,
                    presentation: .compactReview(.interactiveRequest),
                    headline: String(localized: "Input needed (\(position) of \(total))"),
                    fullCommandText: nil,
                    inlineCommandText: nil,
                    primaryActionTitle: String(localized: "Review"),
                    compactSubtitle: String(localized: "Open to enter securely"),
                    symbol: symbol
                )
            }

            if case .clarify(let questions) = request.kind, questions.count == 1, !questions[0].multiSelect {
                let visibleQuestion = VisibleText.of(questions[0].question.trimmingCharacters(in: .whitespacesAndNewlines))
                let presentation = inlineFit.evaluate(visibleQuestion)
                let isInline = presentation == .inlineFull
                return Decision(
                    item: shown.item,
                    requestID: request.id,
                    position: position,
                    total: total,
                    presentation: presentation,
                    headline: isInline
                        ? String(localized: "Question · \(position) of \(total)")
                        : String(localized: "Question (\(position) of \(total))"),
                    fullCommandText: visibleQuestion.isEmpty ? nil : visibleQuestion,
                    inlineCommandText: isInline ? visibleQuestion : nil,
                    primaryActionTitle: isInline ? String(localized: "Answer") : String(localized: "Review"),
                    compactSubtitle: isInline ? nil : String(localized: "Open to read full question and answer"),
                    symbol: symbol
                )
            }

            return Decision(
                item: shown.item,
                requestID: request.id,
                position: position,
                total: total,
                presentation: .compactReview(.interactiveRequest),
                headline: String(localized: "Input needed (\(position) of \(total))"),
                fullCommandText: nil,
                inlineCommandText: nil,
                primaryActionTitle: String(localized: "Review"),
                compactSubtitle: String(localized: "Open to respond"),
                symbol: symbol
            )
        }
    }

    private static func appendRefusal(
        id: String,
        message: String,
        to refusals: inout [Refusal],
        seen: inout Set<String>
    ) {
        let visible = VisibleText.of(message.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !visible.isEmpty, !seen.contains(visible) else { return }
        seen.insert(visible)
        refusals.append(Refusal(id: id, message: visible))
    }

    private static func helperFailureTitle(goal: String, exitCode: Int?) -> String {
        let trimmedGoal = VisibleText.of(goal.trimmingCharacters(in: .whitespacesAndNewlines))
        let base = trimmedGoal.isEmpty ? String(localized: "Helper failed") : String(localized: "Helper · \(trimmedGoal)")
        if let exitCode, !base.contains("exit \(exitCode)") {
            return "\(base) (exit \(exitCode))"
        }
        return base
    }

    private static func toolFailureTitle(_ tool: ToolActivity, exitCode: Int?) -> String {
        if tool.name == "terminal" {
            let label = tool.startedCommand.map { ProcessNaming.name(for: $0) } ?? String(localized: "Command")
            if let exitCode, exitCode != 0 {
                return String(localized: "\(label) failed (exit \(exitCode))")
            }
            return String(localized: "\(label) failed")
        }
        let descriptor = ToolDescriptor.describe(tool.name)
        return String(localized: "\(descriptor.doneTitle) failed")
    }

    private static func failureDetail(
        for tool: ToolActivity,
        fallback: String = String(localized: "Inspect failure")
    ) -> String {
        guard !WebStep.hidesArguments(tool.name) else { return fallback }
        if let raw = [tool.output, tool.result].lazy.compactMap({ $0 }).compactMap(ToolDisplayCache.json).first {
            if let error = raw["error"]?.stringValue ?? raw["message"]?.stringValue,
               let line = firstNonEmptyLine(error) {
                return line
            }
            var parts: [String] = []
            if let out = raw["output"]?.stringValue ?? raw["stdout"]?.stringValue, !out.isEmpty {
                parts.append(out)
            }
            if let err = raw["stderr"]?.stringValue, !err.isEmpty {
                parts.append(err)
            }
            if let line = parts
                .joined(separator: "\n")
                .split(whereSeparator: \.isNewline)
                .map({ $0.trimmingCharacters(in: .whitespaces) })
                .last(where: { !$0.isEmpty }) {
                return line
            }
        }
        if let output = tool.commandOutput, let line = output.lines.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return line.trimmingCharacters(in: .whitespaces)
        }
        for raw in [tool.output, tool.result].compactMap({ $0 }) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("{") else { continue }
            if let line = firstNonEmptyLine(trimmed) { return line }
        }
        if let preview = tool.detailsPreview, let line = firstNonEmptyLine(preview) {
            return line
        }
        return fallback
    }

    private static func extractExitCode(from text: String?) -> Int? {
        guard let text, !text.isEmpty else { return nil }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{"),
           let json = ToolDisplayCache.json(text) {
            let code = json["exit_code"]?.truncatedIntValue ?? json["returncode"]?.truncatedIntValue
            if let code, code != 0 { return code }
        }
        let lowered = text.lowercased()
        for prefix in ["exit code: ", "exit code ", "exit status ", "exit_code=", "exit_code: ", "exited with ", "exit "] {
            if let range = lowered.range(of: prefix) {
                let digits = lowered[range.upperBound...].prefix { $0.isNumber }
                if let code = Int(digits), code != 0 { return code }
            }
        }
        return nil
    }

    private static func firstNonEmptyLine(_ text: String?) -> String? {
        text?.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
    }

    private static func resolveDuration(turn: AssistantTurn, helpers: [Helper], now: Date?) -> TimeInterval? {
        if let start = turn.startedAt, let end = turn.finishedAt {
            return max(0, end.timeIntervalSince(start))
        }
        if turn.isWorking, let start = turn.startedAt, let now {
            return max(0, now.timeIntervalSince(start))
        }
        let helperDurations = helpers.compactMap(\.durationSeconds).filter(\.isFinite)
        if let longest = helperDurations.max() {
            return max(0, longest)
        }
        return nil
    }
}

// MARK: - Turn Header Hysteresis

/// Holds transient turn-header labels for at least `minimumHold` (0.6 s by default) so rapid step
/// transitions never flicker (`docs/chat.md` §2).
public struct TurnHeaderHysteresis: Sendable, Equatable {
    /// Minimum dwell time for transient working labels (`0.6 s`).
    public static let defaultMinimumHold: TimeInterval = 0.6

    public struct Update: Sendable, Equatable {
        /// The label to render right now.
        public var displayed: String
        /// True when `displayed` changed on this call.
        public var changed: Bool
        /// Remaining seconds until a deferred `pendingLabel` should be flushed; nil when settled.
        public var pendingWait: TimeInterval?

        public init(displayed: String, changed: Bool, pendingWait: TimeInterval? = nil) {
            self.displayed = displayed
            self.changed = changed
            self.pendingWait = pendingWait
        }
    }

    public var minimumHold: TimeInterval
    public private(set) var displayedLabel: String?
    public private(set) var displayedAt: Date?
    public private(set) var pendingLabel: String?

    public init(minimumHold: TimeInterval = Self.defaultMinimumHold) {
        self.minimumHold = max(0, minimumHold)
    }

    /// Proposes a new header label at `now`. Set `immediate: true` for urgent transitions that must
    /// never wait (first label, streaming prose arrival, waiting on the person, or turn completion).
    @discardableResult
    public mutating func propose(_ label: String, at now: Date, immediate: Bool = false) -> Update {
        guard let current = displayedLabel, let shownAt = displayedAt else {
            displayedLabel = label
            displayedAt = now
            pendingLabel = nil
            return Update(displayed: label, changed: true, pendingWait: nil)
        }

        if label == current {
            pendingLabel = nil
            return Update(displayed: current, changed: false, pendingWait: nil)
        }

        let elapsed = max(0, now.timeIntervalSince(shownAt))
        if immediate || elapsed >= minimumHold {
            displayedLabel = label
            displayedAt = now
            pendingLabel = nil
            return Update(displayed: label, changed: true, pendingWait: nil)
        }

        pendingLabel = label
        return Update(displayed: current, changed: false, pendingWait: minimumHold - elapsed)
    }

    /// Promotes any deferred `pendingLabel` once `minimumHold` has elapsed.
    @discardableResult
    public mutating func flush(at now: Date) -> Update? {
        guard let pending = pendingLabel else { return nil }
        guard let current = displayedLabel, let shownAt = displayedAt else {
            displayedLabel = pending
            displayedAt = now
            pendingLabel = nil
            return Update(displayed: pending, changed: true, pendingWait: nil)
        }

        let elapsed = max(0, now.timeIntervalSince(shownAt))
        if elapsed >= minimumHold {
            displayedLabel = pending
            displayedAt = now
            pendingLabel = nil
            return Update(displayed: pending, changed: true, pendingWait: nil)
        }

        return Update(displayed: current, changed: false, pendingWait: minimumHold - elapsed)
    }

    /// Clears all displayed and pending label state.
    public mutating func reset() {
        displayedLabel = nil
        displayedAt = nil
        pendingLabel = nil
    }
}

// MARK: - Turn Header Motion & Streaming Continuity

/// Pure presentation state for the turn header (`docs/chat.md` §4a, `blocks/polish-continuity.elyx`).
/// Enforces strictly one moving indicator per place: shimmering words while working before prose,
/// then immediately **still** (`motion == .still`) the instant reply prose streams — even if a
/// transient status or stopping label takes precedence while prose is present.
public struct TurnHeaderState: Sendable, Equatable {
    public enum Phase: Sendable, Hashable {
        case working
        case streamingProse
        case waitingForApproval
        case waitingForAnswer
        case stopping
        case finished
        case stopped
        case failed
    }

    public enum Motion: Sendable, Hashable {
        case shimmer
        case still
    }

    public var phase: Phase
    public var title: String
    public var motion: Motion
    public var tone: OutcomeWorkSummary.Tone
    /// True when this transition should bypass `TurnHeaderHysteresis` (streaming prose, waiting, or end).
    public var bypassesHold: Bool
    /// Tabular elapsed time appended past 10 s while thinking or running a step ("08s" / "12s").
    public var elapsedText: String?

    public var shimmers: Bool { motion == .shimmer }

    /// Full title with tabular elapsed suffix when present.
    public var displayTitle: String {
        if let elapsedText { return "\(title) · \(elapsedText)" }
        return title
    }

    /// Resolves the turn header state from a turn and its current live signals.
    public static func resolve(
        turn: AssistantTurn,
        status: String? = nil,
        statusWaits: Bool = false,
        waitsForAnswer: Bool = false,
        isStopping: Bool = false,
        runningHelpersCount: Int = 0,
        finishedHelpersCount: Int = 0,
        reduceMotion: Bool = false,
        lowPowerMode: Bool = false,
        now: Date? = nil
    ) -> TurnHeaderState {
        let motionAllowed = !reduceMotion && !lowPowerMode
        let totalHelpers = runningHelpersCount + finishedHelpersCount
        let trimmedStatus = status?.trimmingCharacters(in: .whitespacesAndNewlines)
        let statusText = trimmedStatus.flatMap { $0.isEmpty ? nil : $0 }
        // Consistent prose signal: matches `LiveTurn.isStreamingProse` and suppresses shimmer immediately.
        let hasStreamingProse = turn.state == .streaming
            && !turn.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        if turn.state == .waitingForApproval {
            return TurnHeaderState(
                phase: .waitingForApproval,
                title: String(localized: "Waiting for your approval"),
                motion: .still,
                tone: .warning,
                bypassesHold: true,
                elapsedText: nil
            )
        }

        if waitsForAnswer && turn.isWorking && !isStopping {
            return TurnHeaderState(
                phase: .waitingForAnswer,
                title: String(localized: "Waiting for your answer"),
                motion: .still,
                tone: .warning,
                bypassesHold: true,
                elapsedText: nil
            )
        }

        if isStopping && turn.isWorking {
            return TurnHeaderState(
                phase: .stopping,
                title: String(localized: "Stopping…"),
                motion: (motionAllowed && !hasStreamingProse) ? .shimmer : .still,
                tone: .neutral,
                bypassesHold: true,
                elapsedText: nil
            )
        }

        // The instant reply prose starts streaming, the header goes still (`docs/chat.md` §4a),
        // even when a transient status label takes precedence over the generic streaming label.
        if hasStreamingProse {
            let streamingTitle: String
            if let statusText {
                streamingTitle = statusText
            } else if totalHelpers > 0 {
                streamingTitle = totalHelpers == 1
                    ? String(localized: "Working · 1 helper")
                    : String(localized: "Working · \(totalHelpers) helpers")
            } else {
                switch turn.toolCount {
                case 0: streamingTitle = String(localized: "Working")
                case 1: streamingTitle = String(localized: "Working · 1 tool")
                case let count: streamingTitle = String(localized: "Working · \(count) tools")
                }
            }
            return TurnHeaderState(
                phase: .streamingProse,
                title: streamingTitle,
                motion: .still,
                tone: .neutral,
                bypassesHold: true,
                elapsedText: nil
            )
        }

        if turn.isWorking || runningHelpersCount > 0 {
            let title: String
            if let statusText {
                title = statusText
            } else if runningHelpersCount > 0 {
                title = runningHelpersCount == 1
                    ? String(localized: "Working with 1 helper…")
                    : String(localized: "Working with \(runningHelpersCount) helpers…")
            } else if let current = turn.steps.last {
                switch current {
                case .tool(let tool) where tool.status == .running:
                    title = ToolDescriptor.describe(tool.name).activeTitle + "…"
                case .subagent(let agent) where agent.status == .running:
                    title = String(localized: "Working with subagents…")
                default:
                    title = String(localized: "Thinking…")
                }
            } else {
                title = String(localized: "Thinking…")
            }

            let elapsedText: String? = if statusText == nil, runningHelpersCount == 0, let now {
                elapsedSuffix(for: turn, title: title, now: now)
            } else {
                nil
            }
            let holdsStill = statusWaits && statusText != nil
            return TurnHeaderState(
                phase: .working,
                title: title,
                motion: (motionAllowed && !holdsStill && !hasStreamingProse) ? .shimmer : .still,
                tone: .neutral,
                bypassesHold: false,
                elapsedText: elapsedText
            )
        }

        let phase: Phase = switch turn.state {
        case .stopped: .stopped
        case .failed: .failed
        case .complete, .streaming, .waitingForApproval: .finished
        }

        return TurnHeaderState(
            phase: phase,
            title: doneTitle(for: turn, totalHelpers: totalHelpers),
            motion: .still,
            tone: .neutral,
            bypassesHold: true,
            elapsedText: nil
        )
    }

    private static func elapsedSuffix(for turn: AssistantTurn, title: String, now: Date) -> String? {
        let anchor: Date? = if let stepStart = turn.runningStepStart {
            stepStart
        } else if title == String(localized: "Thinking…") {
            turn.startedAt
        } else {
            nil
        }
        guard let anchor else { return nil }
        let elapsed = now.timeIntervalSince(anchor)
        guard elapsed >= 10 else { return nil }
        return WorkLine.tabularDuration(elapsed, style: .livePadded)
    }

    private static func doneTitle(for turn: AssistantTurn, totalHelpers: Int) -> String {
        let duration = turn.finishedAt.flatMap { end in turn.startedAt.map { max(0, end.timeIntervalSince($0)) } }
        let time = duration.map { WorkLine.tabularDuration($0, style: .compact) }
        if totalHelpers > 0 {
            let team = totalHelpers == 1 ? String(localized: "1 helper") : String(localized: "\(totalHelpers) helpers")
            return time.map { String(localized: "Worked for \($0) · \(team)") } ?? String(localized: "Worked with \(team)")
        }
        if let line = WorkLine.text(for: turn) { return line }
        switch (turn.toolCount, time) {
        case (0, let time?): return String(localized: "Thought for \(time)")
        case (0, nil): return String(localized: "Thoughts")
        case (let count, let time?):
            return count == 1
                ? String(localized: "Worked for \(time) · 1 tool")
                : String(localized: "Worked for \(time) · \(count) tools")
        case (let count, nil):
            return count == 1 ? String(localized: "Used 1 tool") : String(localized: "Used \(count) tools")
        }
    }
}

// MARK: - Unread Steer Indicator

/// Visual indicator state for a mid-turn Steer bubble (`docs/follow-ups.md` §1–2, `docs/chat.md` §4a).
/// Unread steers always show a dashed border (`[4, 3]`, `1 pt`) with **no spinner**, keeping
/// strictly one moving indicator per place.
public struct SteerIndicatorState: Sendable, Hashable {
    public enum Phase: Sendable, Hashable {
        /// Accepted by Hermes into the running turn; waiting to be read after the current step.
        case unreadWaiting
        /// Turn ended before reading; Hermes carries it into the next turn.
        case unreadCarriedOver
        /// Read by Hermes; solid bubble paired with an inline "Read your note" step.
        case read
        /// Confirmed unread after the turn ended without carrying it over (`steerMissed`).
        case missed
    }

    public enum BorderStyle: Sendable, Hashable {
        case dashed(dash: Double, gap: Double, lineWidth: Double)
        case solid

        public static let standardDashed = BorderStyle.dashed(dash: 4, gap: 3, lineWidth: 1)
    }

    public let phase: Phase
    public let borderStyle: BorderStyle
    /// Always `false`: unread steers use a dashed border only, never a spinner (`docs/chat.md` §4a).
    public let showsSpinner: Bool
    public let isPending: Bool
    public let showsReadStep: Bool
    public let showsMissedRecovery: Bool

    public init(phase: Phase) {
        self.phase = phase
        self.showsSpinner = false
        switch phase {
        case .unreadWaiting, .unreadCarriedOver:
            self.borderStyle = .standardDashed
            self.isPending = true
            self.showsReadStep = false
            self.showsMissedRecovery = false
        case .read:
            self.borderStyle = .solid
            self.isPending = false
            self.showsReadStep = true
            self.showsMissedRecovery = false
        case .missed:
            self.borderStyle = .solid
            self.isPending = false
            self.showsReadStep = false
            self.showsMissedRecovery = true
        }
    }

    /// Maps a settled `SteerOutcome` (`docs/follow-ups.md` §2) to its in-transcript steer indicator.
    ///
    /// Returns `nil` for `.nextMessage` (sent to Up Next automatically), `.heldByHermes` (held by
    /// the gateway in the queue tray while compacting), and `.redirected`. `.missed` is reserved
    /// exclusively for steers confirmed unread after the turn ended without carrying them over.
    public static func forOutcome(_ outcome: SteerOutcome) -> SteerIndicatorState? {
        switch outcome {
        case .accepted, .unknown:
            SteerIndicatorState(phase: .unreadWaiting)
        case .redirected, .heldByHermes, .nextMessage:
            nil
        }
    }
}
