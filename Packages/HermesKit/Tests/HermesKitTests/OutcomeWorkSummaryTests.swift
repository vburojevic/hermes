import Foundation
import Testing
@testable import HermesKit

@Suite("Outcome-first collapsed work, header hysteresis, and unread Steer state")
struct OutcomeWorkSummaryTests {
    // MARK: - Helpers

    private static func makeDiff(path: String, added: Int, removed: Int) -> String {
        var lines = [
            "--- a/\(path)",
            "+++ b/\(path)",
            "@@ -1,\(max(1, removed)) +1,\(max(1, added)) @@",
        ]
        for i in 0..<removed { lines.append("-old line \(i)") }
        for i in 0..<added { lines.append("+new line \(i)") }
        return lines.joined(separator: "\n")
    }

    private static func makePatchStep(
        id: String,
        path: String,
        added: Int,
        removed: Int,
        error: String? = nil,
        status: ToolActivity.Status? = nil
    ) -> AssistantStep {
        var result: [String: JSONValue] = ["success": .bool(error == nil)]
        if error == nil {
            result["diff"] = .string(makeDiff(path: path, added: added, removed: removed))
        } else if let error {
            result["error"] = .string(error)
        }
        let encoded = String(decoding: try! JSONEncoder().encode(JSONValue.object(result)), as: UTF8.self)
        let resolvedStatus = status ?? (error == nil ? .succeeded : .failed)
        return .tool(ToolActivity(
            id: id,
            name: "patch",
            arguments: .object([
                "path": .string(path),
                "old_string": .string("old line"),
                "new_string": .string("new line"),
            ]),
            result: encoded,
            status: resolvedStatus
        ))
    }

    // MARK: - Outcome-first priority ordering

    @Test func ranksDecisionThenFailuresThenRefusalsThenChangesThenRoutineSummary() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        let end = start.addingTimeInterval(42)

        let command = #"git tag -a v1.4.0-beta.2 -m "Beta 2" && git push origin v1.4.0-beta.2"#
        let approval = ApprovalRequest(
            requestID: "req-tag-1",
            command: command,
            description: "Create and push release tag",
            choices: [.once, .deny]
        )
        let secondApproval = ApprovalRequest(
            requestID: "req-tag-2",
            command: "rm -rf build/",
            description: "Clean build folder",
            choices: [.once, .deny]
        )

        var failedHelper = Helper(id: "sa-fail", goal: "UI tests failed", status: .failed)
        failedHelper.failureText = "ComposerAnchorUITests failed (exit 1)"
        let doneHelpers = (1...3).map { index in
            Helper(id: "sa-ok-\(index)", goal: "Helper \(index)", status: .completed)
        }

        let steps: [AssistantStep] = [
            .tool(ToolActivity(id: "t-del", name: "delegate_task", status: .succeeded)),
            .tool(ToolActivity(id: "t-1", name: "read_file", status: .succeeded)),
            .tool(ToolActivity(id: "t-2", name: "search_files", status: .succeeded)),
            .tool(ToolActivity(id: "t-3", name: "terminal", status: .succeeded)),
            Self.makePatchStep(id: "t-4", path: "/repo/App/ComposerView.swift", added: 60, removed: 8),
            Self.makePatchStep(id: "t-5", path: "/repo/App/FollowUpComposer.swift", added: 24, removed: 4),
            .tool(ToolActivity(
                id: "t-refused",
                name: "terminal",
                result: "BLOCKED: I can't push directly to the protected release tag without an approved CI run first.",
                status: .failed
            )),
            // Duplicate subagent id already passed in `helpers` must not double-count.
            .subagent(SubagentActivity(id: "sa-ok-1", goal: "Helper 1", summary: "Done", status: .succeeded)),
        ]

        let turn = AssistantTurn(
            id: "turn-1",
            steps: steps,
            answer: "",
            state: .complete,
            startedAt: start,
            finishedAt: end
        )

        let waiting = WaitingItem.all(approvals: [approval, secondApproval], requests: [])
        let summary = OutcomeWorkSummary.resolve(
            turn: turn,
            waitingItems: waiting,
            helpers: [failedHelper] + doneHelpers,
            inlineFit: .confirmedLayout(decodedText: command, fitsWithoutTruncation: true, wrappedLineCount: 2)
        )

        // Strictly one decision first, then failure, then neutral refusal, then verified file changes, then routine count.
        #expect(summary.entries.count == 5)
        #expect(summary.entries.map(\.priority) == [.decision, .outcome, .outcome, .outcome, .routine])

        // 1. One full reviewable decision first.
        let decision = try #require(summary.decision)
        #expect(decision.requestID == "req-tag-1")
        #expect(decision.position == 1)
        #expect(decision.total == 2)
        #expect(decision.presentation == .inlineFull)
        #expect(decision.allowsInlineApproval)
        #expect(!decision.requiresCompactReview)
        #expect(decision.inlineCommandText == command)
        #expect(decision.tone == .warning)
        #expect(decision.primaryActionTitle == "Allow Once")

        // 2a. Real helper failure second, styled as danger.
        #expect(summary.failures.count == 1)
        let failure = try #require(summary.failures.first)
        #expect(failure.tone == .danger)
        #expect(failure.exitCode == 1)
        #expect(failure.title.contains("Helper · UI tests failed"))

        // 2b. Refusal stays strictly neutral (hand.raised, never red).
        #expect(summary.refusals.count == 1)
        let refusal = try #require(summary.refusals.first)
        #expect(refusal.tone == .neutral)
        #expect(refusal.symbol == "hand.raised")
        #expect(refusal.message == "I can't push directly to the protected release tag without an approved CI run first.")

        // 2c. Verified file changes from TurnChanges.
        let changes = try #require(summary.fileChanges)
        #expect(changes.fileCount == 2)
        #expect(changes.addedLines == 84)
        #expect(changes.removedLines == 12)
        #expect(changes.title == "2 files changed · +84 \u{2212}12")
        #expect(changes.reviewTitle == "2 files changed · Review")
        #expect(changes.subtitle == "ComposerView.swift, FollowUpComposer.swift")
        #expect(changes.actionTitle == "Review")
        #expect(changes.tone == .neutral)

        // 3. Compact count for finished helpers and routine successful steps third (delegate_task not double-counted).
        let routine = try #require(summary.routine)
        #expect(routine.finishedHelpersCount == 3)
        #expect(routine.runningHelpersCount == 0)
        #expect(routine.routineStepsCount == 5)
        #expect(routine.formattedDuration == "42s")
        #expect(routine.line == "3 helpers done · 5 steps · 42s")
        #expect(routine.isExpandable)
    }

    @Test func failedOnlyEditsSurfaceAsFailureNotVerifiedFileChanges() throws {
        // Patch step reported .succeeded on the wire, but its JSON result says success: false.
        let failedPatch = Self.makePatchStep(
            id: "p-fail",
            path: "/repo/App/Broken.swift",
            added: 0,
            removed: 0,
            error: "old_string not found in file",
            status: .succeeded
        )
        let turn = AssistantTurn(id: "t-edit-fail", steps: [failedPatch], state: .complete)
        let changes = TurnChanges.of(turn)
        #expect(!changes.hasVerifiedChanges)
        #expect(changes.verifiedTitle == nil)
        #expect(changes.verifiedReviewSummary == nil)

        let summary = OutcomeWorkSummary.resolve(turn: turn)
        #expect(summary.fileChanges == nil)
        #expect(summary.failures.count == 1)
        #expect(summary.failures[0].tone == .danger)
        #expect(summary.failures[0].title == "Broken.swift edit failed")
        #expect(summary.failures[0].detail == "old_string not found in file")
        // A failed edit must not be counted as a routine successful step.
        #expect(summary.routine == nil)
    }

    @Test func selectedWaitingIDSelectsExactDecisionByID() throws {
        let first = ApprovalRequest(requestID: "req-1", command: "ls -la", description: nil, choices: [.once, .deny])
        let second = ApprovalRequest(requestID: "req-2", command: "git status", description: nil, choices: [.once, .deny])
        let items = WaitingItem.all(approvals: [first, second], requests: [])

        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t"),
            waitingItems: items,
            selectedWaitingID: items[1].id,
            inlineFit: .confirmedLayout(decodedText: "git status", fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        let decision = try #require(summary.decision)
        #expect(decision.requestID == "req-2")
        #expect(decision.position == 2)
        #expect(decision.total == 2)
        #expect(decision.inlineCommandText == "git status")
        #expect(decision.allowsInlineApproval)
    }

    // MARK: - Approval safety: missing/blank command, choices, wrapping & fit confirmation

    @Test func missingBlankDescriptionOnlyAndDenyOnlyApprovalsNeverUnlockInlineAllow() throws {
        let nilCommand = ApprovalRequest(requestID: "req-nil", command: nil, description: nil, choices: [.once, .deny])
        let blankCommand = ApprovalRequest(requestID: "req-blank", command: "   \n\t  ", description: nil, choices: [.once, .deny])
        let descriptionOnly = ApprovalRequest(
            requestID: "req-desc",
            command: nil,
            description: "Clean derived data folder",
            choices: [.once, .deny]
        )
        let denyOnly = ApprovalRequest(
            requestID: "req-deny-only",
            command: "git status",
            description: "Inspect repository",
            choices: [.deny]
        )

        for req in [nilCommand, blankCommand, descriptionOnly] {
            let summary = OutcomeWorkSummary.resolve(
                turn: AssistantTurn(id: "t-missing"),
                waitingItems: [.approval(req)],
                inlineFit: .untruncatedPresentation()
            )
            let decision = try #require(summary.decision)
            #expect(decision.presentation == .compactReview(.missingCommand))
            #expect(!decision.allowsInlineApproval)
            #expect(decision.requiresCompactReview)
            #expect(decision.fullCommandText == nil)
            #expect(decision.inlineCommandText == nil)
            #expect(decision.primaryActionTitle == "Review")
        }

        let denyOnlySummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-deny"),
            waitingItems: [.approval(denyOnly)],
            inlineFit: .confirmedLayout(decodedText: "git status", fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        let denyDecision = try #require(denyOnlySummary.decision)
        #expect(denyDecision.presentation == .compactReview(.noOneTimeChoice))
        #expect(!denyDecision.allowsInlineApproval)
        #expect(denyDecision.fullCommandText == "git status")
        #expect(denyDecision.inlineCommandText == nil)
        #expect(denyDecision.primaryActionTitle == "Review")
    }

    @Test func memorySaveApprovalRemainsDistinctFromCommandApprovals() throws {
        var memorySave = ApprovalRequest(
            requestID: "req-mem",
            command: "Prefers 24-hour times",
            description: "Save to memory: add to user profile",
            choices: [.once, .deny]
        )
        memorySave.title = "Save to memory?"
        #expect(memorySave.isMemorySave)

        // Default unverified fit withholds inline Save until layout confirms visibility.
        let unverified = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-mem-1"),
            waitingItems: [.approval(memorySave)]
        )
        let unverifiedDecision = try #require(unverified.decision)
        #expect(unverifiedDecision.presentation == .compactReview(.unverifiedLayoutFit))
        #expect(!unverifiedDecision.allowsInlineApproval)
        #expect(unverifiedDecision.symbol == "brain")
        #expect(unverifiedDecision.primaryActionTitle == "Review")

        // Confirmed layout unlocks inline Save.
        let confirmed = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-mem-2"),
            waitingItems: [.approval(memorySave)],
            inlineFit: .confirmedLayout(decodedText: "Prefers 24-hour times", fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        let confirmedDecision = try #require(confirmed.decision)
        #expect(confirmedDecision.presentation == .inlineFull)
        #expect(confirmedDecision.allowsInlineApproval)
        #expect(confirmedDecision.primaryActionTitle == "Save")
        #expect(confirmedDecision.inlineCommandText == "Prefers 24-hour times")

        // Deny-only memory save never offers inline Save.
        var denyOnlyMemory = memorySave
        denyOnlyMemory.choices = [.deny]
        let deniedSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-mem-3"),
            waitingItems: [.approval(denyOnlyMemory)],
            inlineFit: .untruncatedPresentation()
        )
        let deniedDecision = try #require(deniedSummary.decision)
        #expect(deniedDecision.presentation == .compactReview(.noOneTimeChoice))
        #expect(!deniedDecision.allowsInlineApproval)
        #expect(deniedDecision.primaryActionTitle == "Review")
    }

    @Test func unverifiedFitDefaultsToReviewAndRejectsWrappedCommandBelowCharacterCap() throws {
        // 160-character single unbroken line: below 200-char cap and 1 explicit line,
        // but wraps to 5 lines in a 362 pt phone column.
        let wrappedCommand = "xcodebuild -scheme Hermes -destination platform=iOS_Simulator,name=iPhone_17_Pro SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG_VERIFY_OUTCOME_SUMMARY_RENDERING_MODE"
        #expect(wrappedCommand.count < OutcomeWorkSummary.InlineFit.defaultMaxCharacters)
        #expect(!wrappedCommand.contains("\n"))

        let approval = ApprovalRequest(
            requestID: "req-wrap",
            command: wrappedCommand,
            description: "Build iOS simulator",
            choices: [.once, .deny]
        )

        // Default `.unverified` fit NEVER certifies an unmeasured command as inline-safe.
        let defaultSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-default"),
            waitingItems: [.approval(approval)]
        )
        let defaultDecision = try #require(defaultSummary.decision)
        #expect(defaultDecision.presentation == .compactReview(.unverifiedLayoutFit))
        #expect(!defaultDecision.allowsInlineApproval)
        #expect(defaultDecision.inlineCommandText == nil)
        #expect(defaultDecision.fullCommandText == wrappedCommand)
        #expect(defaultDecision.primaryActionTitle == "Review")

        // Layout confirms the wrapped command truncated / overflowed the 4-line box -> Review.
        let truncatedSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-trunc"),
            waitingItems: [.approval(approval)],
            inlineFit: .confirmedLayout(decodedText: wrappedCommand, fitsWithoutTruncation: false, wrappedLineCount: 5)
        )
        let truncatedDecision = try #require(truncatedSummary.decision)
        #expect(truncatedDecision.presentation == .compactReview(.commandTooLong))
        #expect(!truncatedDecision.allowsInlineApproval)
        #expect(truncatedDecision.inlineCommandText == nil)
        #expect(truncatedDecision.primaryActionTitle == "Review")

        // Even if `fitsWithoutTruncation` were true, a measured wrappedLineCount > maxLines still falls back to Review.
        let overLinesSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-overlines"),
            waitingItems: [.approval(approval)],
            inlineFit: .confirmedLayout(decodedText: wrappedCommand, fitsWithoutTruncation: true, wrappedLineCount: 5, maxCharacters: 200, maxLines: 4)
        )
        #expect(overLinesSummary.decision?.presentation == .compactReview(.commandTooLong))
        #expect(overLinesSummary.decision?.allowsInlineApproval == false)

        // Mismatched / stale confirmation text for a different command is rejected.
        let staleSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-stale"),
            waitingItems: [.approval(approval)],
            inlineFit: .confirmedLayout(decodedText: "git status", fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        #expect(staleSummary.decision?.presentation == .compactReview(.unverifiedLayoutFit))
        #expect(staleSummary.decision?.allowsInlineApproval == false)

        // An untruncated presentation surface (no line limit) permits inline Allow within caps.
        let untruncatedSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-untrunc"),
            waitingItems: [.approval(approval)],
            inlineFit: .untruncatedPresentation(maxCharacters: 200, maxLines: 4)
        )
        #expect(untruncatedSummary.decision?.presentation == .inlineFull)
        #expect(untruncatedSummary.decision?.allowsInlineApproval == true)
    }

    @Test func longCommandForcesCompactReviewWithoutInlineAllow() throws {
        let longCommand = "xcodebuild -project Hermes.xcodeproj -scheme Hermes -configuration Release " +
            Array(repeating: "OTHER_SWIFT_FLAGS=-DVERIFY", count: 10).joined(separator: " ")
        let approval = ApprovalRequest(
            requestID: "req-long",
            command: longCommand,
            description: "Build release",
            choices: [.once, .deny]
        )

        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-long"),
            waitingItems: [.approval(approval)],
            inlineFit: .untruncatedPresentation(maxCharacters: 120, maxLines: 4)
        )
        let decision = try #require(summary.decision)
        #expect(decision.presentation == .compactReview(.commandTooLong))
        #expect(!decision.allowsInlineApproval)
        #expect(decision.requiresCompactReview)
        #expect(decision.inlineCommandText == nil)
        #expect(decision.fullCommandText == longCommand)
        #expect(decision.primaryActionTitle == "Review")
        #expect(decision.headline == "Approval needed (1 of 1)")
    }

    @Test func multilineCommandOverLineBudgetForcesCompactReview() throws {
        let script = ["echo 1", "echo 2", "echo 3", "echo 4", "echo 5"].joined(separator: "\n")
        let approval = ApprovalRequest(requestID: "req-lines", command: script, description: nil, choices: [.once, .deny])

        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-lines"),
            waitingItems: [.approval(approval)],
            inlineFit: .untruncatedPresentation(maxCharacters: 200, maxLines: 4)
        )
        let decision = try #require(summary.decision)
        #expect(decision.presentation == .compactReview(.commandTooLong))
        #expect(!decision.allowsInlineApproval)
        #expect(decision.inlineCommandText == nil)
        #expect(decision.primaryActionTitle == "Review")
    }

    @Test func flaggedApprovalNeverAllowsInlineEvenWhenShort() throws {
        var flagged = ApprovalRequest(requestID: "req-flag", command: "rm -rf /tmp/test", description: nil, choices: [.once, .deny])
        flagged.smartDenied = true

        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-flag"),
            waitingItems: [.approval(flagged)],
            inlineFit: .untruncatedPresentation()
        )
        let decision = try #require(summary.decision)
        #expect(decision.presentation == .compactReview(.flaggedSafetyCheck))
        #expect(!decision.allowsInlineApproval)
        #expect(decision.inlineCommandText == nil)
        #expect(decision.primaryActionTitle == "Review")
        #expect(decision.symbol == "exclamationmark.shield")
    }

    @Test func compactOnlyBudgetWithholdsInlineAllowForCrampedLayouts() throws {
        let approval = ApprovalRequest(requestID: "req-short", command: "git status", description: nil, choices: [.once, .deny])

        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-ax5"),
            waitingItems: [.approval(approval)],
            inlineFit: .compactOnly
        )
        let decision = try #require(summary.decision)
        #expect(decision.presentation == .compactReview(.layoutConstrained))
        #expect(!decision.allowsInlineApproval)
        #expect(decision.inlineCommandText == nil)
        #expect(decision.primaryActionTitle == "Review")
    }

    @Test func hiddenCharactersInApprovalRequireDecodedFitConfirmation() throws {
        let spoofingCommand = "echo hi \u{202E}rm -rf ~"
        let decodedCommand = "echo hi ⟨U+202E⟩rm -rf ~"
        let approval = ApprovalRequest(requestID: "req-bidi", command: spoofingCommand, description: nil, choices: [.once, .deny])

        // Passing the raw undecoded string to confirmedLayout is rejected.
        let rawConfirm = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-bidi-raw"),
            waitingItems: [.approval(approval)],
            inlineFit: .confirmedLayout(decodedText: spoofingCommand, fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        #expect(rawConfirm.decision?.presentation == .compactReview(.unverifiedLayoutFit))
        #expect(rawConfirm.decision?.allowsInlineApproval == false)
        #expect(rawConfirm.decision?.fullCommandText == decodedCommand)

        // Passing the actual VisibleText-decoded string grants inline Full.
        let decodedConfirm = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-bidi-ok"),
            waitingItems: [.approval(approval)],
            inlineFit: .confirmedLayout(decodedText: decodedCommand, fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        let decision = try #require(decodedConfirm.decision)
        #expect(decision.fullCommandText == decodedCommand)
        #expect(decision.inlineCommandText == decodedCommand)
        #expect(decision.allowsInlineApproval)
    }

    @Test func secretRequestNeverExposesTextOrInlineAllow() throws {
        let secret = HermesRequest(id: "srq-sec", method: "secret", kind: .secret(envVar: "API_TOKEN", prompt: "Enter token"))
        let summary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-sec"),
            waitingItems: [.request(secret)],
            inlineFit: .untruncatedPresentation()
        )
        let decision = try #require(summary.decision)
        #expect(decision.presentation == .compactReview(.interactiveRequest))
        #expect(!decision.allowsInlineApproval)
        #expect(decision.fullCommandText == nil)
        #expect(decision.inlineCommandText == nil)
        #expect(decision.primaryActionTitle == "Review")
    }

    // MARK: - Neutral refusal vs real failure classification (wire shapes & false-positive guards)

    @Test func realGatewayDecoderAndTranscriptBuilderClassifyDeniedJSONAndVaultPaymentDeclinedAsNeutralRefusals() throws {
        let deniedJSON = #"{"status":"denied","reason":"Approval denied by user"}"#
        let paymentDeclinedJSON = #"{"success":false,"error_type":"payment_declined","error":"The user did not confirm filling this payment card. Do not retry; ask them instead."}"#

        // 1. Through GatewayTurnDecoder (live socket wire shape).
        var live = LiveTurn(id: "live-wire", sessionID: "sess-wire")
        let events: [GatewayEvent] = [
            GatewayEvent(type: "tool.start", sessionID: "sess-wire", seq: 1, payload: .object([
                "tool_id": .string("c-deny"),
                "name": .string("terminal"),
                "args": .object(["command": .string("rm -rf /tmp/x")]),
            ])),
            GatewayEvent(type: "tool.complete", sessionID: "sess-wire", seq: 2, payload: .object([
                "tool_id": .string("c-deny"),
                "name": .string("terminal"),
                "result_text": .string(deniedJSON),
            ])),
            GatewayEvent(type: "tool.start", sessionID: "sess-wire", seq: 3, payload: .object([
                "tool_id": .string("c-pay"),
                "name": .string("browser_vault"),
                "args": .object(["action": .string("fill"), "handle": .string("vault_9f2b4d6e8a0c")]),
            ])),
            GatewayEvent(type: "tool.complete", sessionID: "sess-wire", seq: 4, payload: .object([
                "tool_id": .string("c-pay"),
                "name": .string("browser_vault"),
                "result_text": .string(paymentDeclinedJSON),
            ])),
            GatewayEvent(type: "message.complete", sessionID: "sess-wire", seq: 5, payload: .object([
                "status": .string("complete"),
                "text": .string("Okay, I didn't run those steps."),
            ])),
        ]
        for event in events {
            for decoded in GatewayTurnDecoder.decode(event) {
                live.apply(decoded)
            }
        }

        // Verify the underlying wire statuses actually match gateway behavior:
        // deniedJSON decoded as `.succeeded`, paymentDeclinedJSON decoded as `.failed`.
        if case .tool(let denyTool) = live.turn.steps[0] {
            #expect(denyTool.status == .succeeded)
        } else {
            Issue.record("Expected first step to be terminal tool")
        }
        if case .tool(let payTool) = live.turn.steps[1] {
            #expect(payTool.status == .failed)
        } else {
            Issue.record("Expected second step to be browser_vault tool")
        }

        let liveSummary = OutcomeWorkSummary.resolve(turn: live.snapshot)
        #expect(liveSummary.failures.isEmpty)
        #expect(liveSummary.routine == nil)
        #expect(liveSummary.refusals.count == 2)
        #expect(liveSummary.refusals.allSatisfy { $0.tone == .neutral && $0.symbol == "hand.raised" })
        #expect(liveSummary.refusals[0].message == "Approval denied by user")
        #expect(liveSummary.refusals[1].message == "Not filled.")

        // 2. Through TranscriptBuilder (stored transcript shape).
        let storedJSON = """
        [
          {"id": 1, "role": "user", "content": "reorder"},
          {"id": 2, "role": "assistant", "content": "", "tool_calls": [
            {"id": "call-1", "type": "function", "function": {"name": "terminal", "arguments": "{\\"command\\":\\"rm -rf /tmp/x\\"}"}},
            {"id": "call-2", "type": "function", "function": {"name": "browser_vault", "arguments": "{\\"action\\":\\"fill\\",\\"handle\\":\\"vault_9f2b4d6e8a0c\\"}"}}
          ]},
          {"id": 3, "role": "tool", "tool_call_id": "call-1", "tool_name": "terminal", "content": "{\\"status\\":\\"denied\\",\\"reason\\":\\"Approval denied by user\\"}"},
          {"id": 4, "role": "tool", "tool_call_id": "call-2", "tool_name": "browser_vault", "content": "{\\"success\\":false,\\"error_type\\":\\"payment_declined\\",\\"error\\":\\"The user did not confirm filling this payment card. Do not retry; ask them instead.\\"}"},
          {"id": 5, "role": "assistant", "content": "Okay, I didn't fill the card."}
        ]
        """
        let messages = try JSONDecoder().decode([SessionMessage].self, from: Data(storedJSON.utf8))
        let transcript = TranscriptBuilder.build(messages)
        guard case .assistant(let storedTurn)? = transcript.last else {
            Issue.record("Expected assistant turn from stored transcript")
            return
        }
        let storedSummary = OutcomeWorkSummary.resolve(turn: storedTurn)
        #expect(storedSummary.failures.isEmpty)
        #expect(storedSummary.routine == nil)
        #expect(storedSummary.refusals.count == 2)
        #expect(storedSummary.refusals[0].message == "Approval denied by user")
        #expect(storedSummary.refusals[1].message == "Not filled.")
    }

    @Test func argumentPreviewsAndIncidentalGuardrailNamesNeverHideRealFailures() throws {
        // Failed read_file of guardrail.swift with file-not-found error must be a real danger failure.
        let failedRead = ToolActivity(
            id: "tool-read-guardrail",
            name: "read_file",
            preview: "guardrail.swift",
            arguments: .object(["path": .string("guardrail.swift")]),
            result: #"{"error":"File not found: guardrail.swift"}"#,
            status: .failed
        )
        // Failed tool whose input preview mentions "approval denied" and whose error body echoes the filename
        // (matching mock `read_file` format: `File not found: <name>`) must stay a real danger failure.
        let failedEchoedFilename = ToolActivity(
            id: "tool-echoed-filename",
            name: "read_file",
            preview: "approval denied.md",
            arguments: .object(["path": .string("/repo/notes/approval denied.md")]),
            result: #"{"error":"File not found: approval denied.md"}"#,
            status: .failed
        )
        // Even an error starting with the filename followed by its extension must not masquerade as a refusal.
        let failedFilenameAtStart = ToolActivity(
            id: "tool-filename-start",
            name: "read_file",
            preview: "approval denied.md",
            arguments: .object(["path": .string("approval denied.md")]),
            result: #"{"error":"approval denied.md: No such file or directory"}"#,
            status: .failed
        )
        // Explicit BLOCKED denial stays neutral refusal.
        let blockedTool = ToolActivity(
            id: "tool-blocked",
            name: "terminal",
            result: "BLOCKED: rm -rf outside workspace is blocked by policy",
            status: .failed
        )
        // Failed helper reporting GuardrailTests failed (exit 1) extracts exit code first -> danger failure.
        var failedGuardrailHelper = Helper(id: "h-guardrail", goal: "Run GuardrailTests", status: .failed)
        failedGuardrailHelper.failureText = "GuardrailTests failed (exit 1)"

        let turn = AssistantTurn(
            id: "t-guardrail-real-fail",
            steps: [.tool(failedRead), .tool(failedEchoedFilename), .tool(failedFilenameAtStart), .tool(blockedTool)],
            state: .complete
        )
        let summary = OutcomeWorkSummary.resolve(turn: turn, helpers: [failedGuardrailHelper])

        #expect(summary.failures.count == 4)
        #expect(summary.failures.allSatisfy { $0.tone == .danger })
        #expect(summary.failures[0].source == .helper(id: "h-guardrail"))
        #expect(summary.failures[0].exitCode == 1)
        #expect(summary.failures[1].detail == "File not found: guardrail.swift")
        #expect(summary.failures[2].detail == "File not found: approval denied.md")
        #expect(summary.failures[3].detail == "approval denied.md: No such file or directory")

        #expect(summary.refusals.count == 1)
        #expect(summary.refusals[0].tone == .neutral)
        #expect(summary.refusals[0].message == "rm -rf outside workspace is blocked by policy")

        // Anchored refusal sentences still classify cleanly as neutral refusals.
        #expect(OutcomeWorkSummary.isRefusalText("Approval denied by user"))
        #expect(OutcomeWorkSummary.isRefusalText("The command was blocked by policy."))
        #expect(!OutcomeWorkSummary.isRefusalText("File not found: approval denied.md"))
        #expect(!OutcomeWorkSummary.isRefusalText("approval denied.md: No such file or directory"))
    }

    @Test func mockCompilerNonZeroExitDecodesAsDangerNotRoutineWhileGrepNoMatchStaysRoutine() throws {
        let compilerDiagnostic = "Widgets.swift:5:43: error: consecutive declarations on a line must be separated by ';'"
        let compilerResultJSON = #"{"output":"Widgets.swift:5:43: error: consecutive declarations on a line must be separated by ';'","exit_code":1}"#

        // 1. Live wire path through GatewayTurnDecoder.
        var live = LiveTurn(id: "live-swiftc", sessionID: "sess-swiftc")
        let liveEvents: [GatewayEvent] = [
            GatewayEvent(type: "tool.start", sessionID: "sess-swiftc", seq: 1, payload: .object([
                "tool_id": .string("c-swiftc"),
                "name": .string("terminal"),
                "args": .object(["command": .string("swiftc -typecheck swift-widgets/*.swift")]),
                "preview": .string("swiftc -typecheck"),
            ])),
            GatewayEvent(type: "tool.complete", sessionID: "sess-swiftc", seq: 2, payload: .object([
                "tool_id": .string("c-swiftc"),
                "name": .string("terminal"),
                "result_text": .string(compilerResultJSON),
            ])),
            GatewayEvent(type: "message.complete", sessionID: "sess-swiftc", seq: 3, payload: .object([
                "status": .string("complete"),
                "text": .string("The type check failed."),
            ])),
        ]
        for event in liveEvents {
            for decoded in GatewayTurnDecoder.decode(event) {
                live.apply(decoded)
            }
        }
        if case .tool(let liveTool) = live.turn.steps.first {
            // Wire heuristic marks non-empty output with exit_code 1 as `.succeeded`.
            #expect(liveTool.status == .succeeded)
        } else {
            Issue.record("Expected terminal step from GatewayTurnDecoder")
        }

        let liveSummary = OutcomeWorkSummary.resolve(turn: live.snapshot)
        #expect(liveSummary.failures.count == 1)
        #expect(liveSummary.failures[0].tone == .danger)
        #expect(liveSummary.failures[0].exitCode == 1)
        #expect(liveSummary.failures[0].detail == compilerDiagnostic)
        #expect(liveSummary.refusals.isEmpty)
        #expect(liveSummary.routine == nil)

        // 2. Stored transcript path through TranscriptBuilder.
        let storedJSON = """
        [
          {"id": 1, "role": "user", "content": "widgets"},
          {"id": 2, "role": "assistant", "content": "", "tool_calls": [
            {"id": "call-swiftc", "type": "function", "function": {"name": "terminal", "arguments": "{\\"command\\":\\"swiftc -typecheck swift-widgets/*.swift\\"}"}}
          ]},
          {"id": 3, "role": "tool", "tool_call_id": "call-swiftc", "tool_name": "terminal", "content": "{\\"output\\":\\"Widgets.swift:5:43: error: consecutive declarations on a line must be separated by ';'\\",\\"exit_code\\":1}"},
          {"id": 4, "role": "assistant", "content": "The type check failed."}
        ]
        """
        let messages = try JSONDecoder().decode([SessionMessage].self, from: Data(storedJSON.utf8))
        let transcript = TranscriptBuilder.build(messages)
        guard case .assistant(let storedTurn)? = transcript.last else {
            Issue.record("Expected assistant turn from TranscriptBuilder")
            return
        }
        if case .tool(let storedTool) = storedTurn.steps.first {
            #expect(storedTool.status == .succeeded)
        } else {
            Issue.record("Expected terminal step from TranscriptBuilder")
        }

        let storedSummary = OutcomeWorkSummary.resolve(turn: storedTurn)
        #expect(storedSummary.failures.count == 1)
        #expect(storedSummary.failures[0].tone == .danger)
        #expect(storedSummary.failures[0].exitCode == 1)
        #expect(storedSummary.failures[0].detail == compilerDiagnostic)
        #expect(storedSummary.refusals.isEmpty)
        #expect(storedSummary.routine == nil)

        // 3. Expected no-match exit 1 from standalone grep or pure-read pipeline stays routine,
        // while ambiguous short-circuit chains (`make test && grep PASS results.txt`), build/test
        // pipelines (`make test | grep PASS`), and grep exit 2 errors remain danger failures.
        let grepNoMatchEmpty = ToolActivity(
            id: "t-grep-empty",
            name: "terminal",
            arguments: .object(["command": .string("grep -rn missingSymbol Sources/")]),
            result: #"{"output":"","exit_code":1}"#,
            status: .failed
        )
        let rgNoMatchText = ToolActivity(
            id: "t-rg-nomatch",
            name: "terminal",
            arguments: .object(["command": .string("cat log.txt | rg -i nonexistent")]),
            result: #"{"output":"No matches found","exit_code":1}"#,
            status: .succeeded
        )
        let shortCircuitChainFailure = ToolActivity(
            id: "t-chain-fail",
            name: "terminal",
            arguments: .object(["command": .string("make test && grep PASS results.txt")]),
            result: #"{"output":"Tests failed","exit_code":1}"#,
            status: .succeeded
        )
        let buildPipelineFailure = ToolActivity(
            id: "t-pipe-fail",
            name: "terminal",
            arguments: .object(["command": .string("make test | grep PASS")]),
            result: #"{"output":"","exit_code":1}"#,
            status: .failed
        )
        let grepRealError = ToolActivity(
            id: "t-grep-err",
            name: "terminal",
            arguments: .object(["command": .string("grep -E '[invalid' Sources/App.swift")]),
            result: #"{"output":"grep: invalid brackets","exit_code":2}"#,
            status: .succeeded
        )
        let searchTurn = AssistantTurn(
            id: "t-search-exits",
            steps: [
                .tool(grepNoMatchEmpty),
                .tool(rgNoMatchText),
                .tool(shortCircuitChainFailure),
                .tool(buildPipelineFailure),
                .tool(grepRealError),
            ],
            state: .complete
        )
        let searchSummary = OutcomeWorkSummary.resolve(turn: searchTurn)
        #expect(searchSummary.failures.count == 3)
        #expect(searchSummary.failures.allSatisfy { $0.tone == .danger })
        #expect(searchSummary.failures[0].exitCode == 1)
        #expect(searchSummary.failures[0].detail == "Tests failed")
        #expect(searchSummary.failures[1].exitCode == 1)
        #expect(searchSummary.failures[2].exitCode == 2)
        #expect(searchSummary.failures[2].detail == "grep: invalid brackets")
        #expect(searchSummary.routine?.routineStepsCount == 2)
    }

    @Test func deniedWriteFileNeverAppearsAsVerifiedChangeAndRetainsPriorSuccessfulDiff() throws {
        let deniedJSON = #"{"status":"denied","reason":"Approval denied by user"}"#

        // 1. Denied-only write_file decoded through GatewayTurnDecoder (wire status `.succeeded`):
        // must produce 1 neutral refusal, 0 failures, and NO verified file change.
        var live = LiveTurn(id: "live-denied-write", sessionID: "sess-denied-write")
        let deniedEvents: [GatewayEvent] = [
            GatewayEvent(type: "tool.start", sessionID: "sess-denied-write", seq: 1, payload: .object([
                "tool_id": .string("w-deny"),
                "name": .string("write_file"),
                "args": .object([
                    "path": .string("/repo/App/Config.swift"),
                    "content": .string("let apiURL = \"https://example.com\"\n"),
                ]),
            ])),
            GatewayEvent(type: "tool.complete", sessionID: "sess-denied-write", seq: 2, payload: .object([
                "tool_id": .string("w-deny"),
                "name": .string("write_file"),
                "result_text": .string(deniedJSON),
            ])),
            GatewayEvent(type: "message.complete", sessionID: "sess-denied-write", seq: 3, payload: .object([
                "status": .string("complete"),
                "text": .string("Okay, I did not write Config.swift."),
            ])),
        ]
        for event in deniedEvents {
            for decoded in GatewayTurnDecoder.decode(event) {
                live.apply(decoded)
            }
        }
        if case .tool(let deniedTool) = live.turn.steps.first {
            #expect(deniedTool.status == .succeeded)
        } else {
            Issue.record("Expected write_file tool step")
        }

        let deniedOnlyChanges = TurnChanges.of(live.snapshot)
        #expect(deniedOnlyChanges.files.isEmpty)
        #expect(!deniedOnlyChanges.hasVerifiedChanges)

        let deniedOnlySummary = OutcomeWorkSummary.resolve(turn: live.snapshot)
        #expect(deniedOnlySummary.refusals.count == 1)
        #expect(deniedOnlySummary.refusals[0].tone == .neutral)
        #expect(deniedOnlySummary.refusals[0].symbol == "hand.raised")
        #expect(deniedOnlySummary.refusals[0].message == "Approval denied by user")
        #expect(deniedOnlySummary.failures.isEmpty)
        #expect(deniedOnlySummary.fileChanges == nil)
        #expect(deniedOnlySummary.routine == nil)

        // 2. Successful edit followed by a denied write_file on the SAME path:
        // retains ONLY the successful diff and surfaces the neutral refusal.
        let path = "/repo/App/Feature.swift"
        let successfulPatch = Self.makePatchStep(id: "p-ok", path: path, added: 1, removed: 1)
        let deniedOverwrite = ToolActivity(
            id: "w-deny-same",
            name: "write_file",
            arguments: .object([
                "path": .string(path),
                "content": .string("line 1\nline 2\nline 3\nline 4\nline 5\n"),
            ]),
            result: deniedJSON,
            status: .succeeded
        )
        let mixedTurn = AssistantTurn(
            id: "t-ok-then-denied",
            steps: [successfulPatch, .tool(deniedOverwrite)],
            state: .complete
        )

        let mixedSummary = OutcomeWorkSummary.resolve(turn: mixedTurn)
        #expect(mixedSummary.refusals.count == 1)
        #expect(mixedSummary.refusals[0].message == "Approval denied by user")
        #expect(mixedSummary.failures.isEmpty)

        let fileChanges = try #require(mixedSummary.fileChanges)
        #expect(fileChanges.fileCount == 1)
        #expect(fileChanges.addedLines == 1)
        #expect(fileChanges.removedLines == 1)
        #expect(fileChanges.failedEditCount == 0)
        #expect(fileChanges.reviewTitle == "1 file changed · Review")
        let changedFile = try #require(fileChanges.turnChanges.file(path))
        #expect(changedFile.change == .modified)
        #expect(changedFile.edits == 1)
        #expect(changedFile.failures.isEmpty)
    }

    @Test func deniedWriteFollowedBySuccessfulRetryNeverUsesRefusedBaselineInLiveOrStoredHistory() throws {
        let deniedJSON = #"{"status":"denied","reason":"Approval denied by user"}"#
        let okJSON = #"{"bytes_written":32}"#
        let path = "/repo/App/RetryTarget.swift"

        func verifyDeniedThenSucceeded(deniedContent: String, acceptedContent: String, label: String) throws {
            // Baseline: a turn containing ONLY the successful write_file without any prior denial.
            var aloneLive = LiveTurn(id: "alone-\(label)", sessionID: "sess-alone-\(label)")
            let aloneEvents: [GatewayEvent] = [
                GatewayEvent(type: "tool.start", sessionID: "sess-alone-\(label)", seq: 1, payload: .object([
                    "tool_id": .string("w-ok"),
                    "name": .string("write_file"),
                    "args": .object(["path": .string(path), "content": .string(acceptedContent)]),
                ])),
                GatewayEvent(type: "tool.complete", sessionID: "sess-alone-\(label)", seq: 2, payload: .object([
                    "tool_id": .string("w-ok"),
                    "name": .string("write_file"),
                    "result_text": .string(okJSON),
                ])),
                GatewayEvent(type: "message.complete", sessionID: "sess-alone-\(label)", seq: 3, payload: .object([
                    "status": .string("complete"),
                    "text": .string("Done."),
                ])),
            ]
            for event in aloneEvents {
                for decoded in GatewayTurnDecoder.decode(event) {
                    aloneLive.apply(decoded)
                }
            }
            let expectedChanges = TurnChanges.of(aloneLive.snapshot)
            #expect(expectedChanges.hasVerifiedChanges)
            let expectedFile = try #require(expectedChanges.file(path))
            #expect(expectedFile.removed == 0)

            // 1. LiveTurn.snapshot path: denied write then successful write on same path.
            var live = LiveTurn(id: "live-\(label)", sessionID: "sess-live-\(label)")
            let liveEvents: [GatewayEvent] = [
                GatewayEvent(type: "tool.start", sessionID: "sess-live-\(label)", seq: 1, payload: .object([
                    "tool_id": .string("w-deny"),
                    "name": .string("write_file"),
                    "args": .object(["path": .string(path), "content": .string(deniedContent)]),
                ])),
                GatewayEvent(type: "tool.complete", sessionID: "sess-live-\(label)", seq: 2, payload: .object([
                    "tool_id": .string("w-deny"),
                    "name": .string("write_file"),
                    "result_text": .string(deniedJSON),
                ])),
                GatewayEvent(type: "tool.start", sessionID: "sess-live-\(label)", seq: 3, payload: .object([
                    "tool_id": .string("w-ok"),
                    "name": .string("write_file"),
                    "args": .object(["path": .string(path), "content": .string(acceptedContent)]),
                ])),
                GatewayEvent(type: "tool.complete", sessionID: "sess-live-\(label)", seq: 4, payload: .object([
                    "tool_id": .string("w-ok"),
                    "name": .string("write_file"),
                    "result_text": .string(okJSON),
                ])),
                GatewayEvent(type: "message.complete", sessionID: "sess-live-\(label)", seq: 5, payload: .object([
                    "status": .string("complete"),
                    "text": .string("Done after approval."),
                ])),
            ]
            for event in liveEvents {
                for decoded in GatewayTurnDecoder.decode(event) {
                    live.apply(decoded)
                }
            }

            let liveSnapshot = live.snapshot
            let liveChanges = TurnChanges.of(liveSnapshot)
            #expect(liveChanges == expectedChanges)

            let liveSummary = OutcomeWorkSummary.resolve(turn: liveSnapshot)
            #expect(liveSummary.refusals.count == 1)
            #expect(liveSummary.refusals[0].message == "Approval denied by user")
            #expect(liveSummary.failures.isEmpty)
            let liveFileChanges = try #require(liveSummary.fileChanges)
            #expect(liveFileChanges.turnChanges == expectedChanges)
            #expect(liveFileChanges.reviewTitle == "1 file changed · Review")
            #expect(liveFileChanges.removedLines == 0)

            // 2. Stored history path through TranscriptBuilder.build (which also calls relateRewrites()).
            let denyArgs = String(decoding: try JSONEncoder().encode(JSONValue.object([
                "path": .string(path),
                "content": .string(deniedContent),
            ])), as: UTF8.self)
            let okArgs = String(decoding: try JSONEncoder().encode(JSONValue.object([
                "path": .string(path),
                "content": .string(acceptedContent),
            ])), as: UTF8.self)
            let storedMessagesJSON = try JSONSerialization.data(withJSONObject: [
                ["id": 1, "role": "user", "content": "write retry"],
                [
                    "id": 2,
                    "role": "assistant",
                    "content": "",
                    "tool_calls": [
                        ["id": "call-deny", "type": "function", "function": ["name": "write_file", "arguments": denyArgs]],
                        ["id": "call-ok", "type": "function", "function": ["name": "write_file", "arguments": okArgs]],
                    ],
                ],
                ["id": 3, "role": "tool", "tool_call_id": "call-deny", "tool_name": "write_file", "content": deniedJSON],
                ["id": 4, "role": "tool", "tool_call_id": "call-ok", "tool_name": "write_file", "content": okJSON],
                ["id": 5, "role": "assistant", "content": "Done after approval."],
            ])
            let storedMessages = try JSONDecoder().decode([SessionMessage].self, from: storedMessagesJSON)
            let transcript = TranscriptBuilder.build(storedMessages)
            guard case .assistant(let storedTurn)? = transcript.last else {
                Issue.record("Expected assistant turn from TranscriptBuilder")
                return
            }

            let storedChanges = TurnChanges.of(storedTurn)
            #expect(storedChanges == expectedChanges)

            let storedSummary = OutcomeWorkSummary.resolve(turn: storedTurn)
            #expect(storedSummary.refusals.count == 1)
            #expect(storedSummary.refusals[0].message == "Approval denied by user")
            #expect(storedSummary.failures.isEmpty)
            let storedFileChanges = try #require(storedSummary.fileChanges)
            #expect(storedFileChanges.turnChanges == expectedChanges)
            #expect(storedFileChanges.reviewTitle == "1 file changed · Review")
            #expect(storedFileChanges.removedLines == 0)
        }

        // Different content: must not show fake removals of the refused draft.
        try verifyDeniedThenSucceeded(
            deniedContent: "let deniedDraft = true\nlet oldValue = 0\n",
            acceptedContent: "let acceptedLine1 = 1\nlet acceptedLine2 = 2\n",
            label: "different"
        )
        // Identical retry content: must not yield an empty diff or lose the successful write.
        try verifyDeniedThenSucceeded(
            deniedContent: "let enabled = true\n",
            acceptedContent: "let enabled = true\n",
            label: "identical"
        )
    }

    @Test func blockedFileEditProducesOneNeutralRefusalAndPreservesIndependentFailuresOnSamePath() throws {
        // 1. Single blocked write_file with path and content must yield 1 neutral refusal, 0 failures, 0 verified changes.
        let blockedWrite = ToolActivity(
            id: "w-blocked",
            name: "write_file",
            arguments: .object([
                "path": .string("/repo/App/Protected.swift"),
                "content": .string("let secret = true\n"),
            ]),
            result: "BLOCKED: denied by user",
            status: .failed
        )
        let blockedOnlyTurn = AssistantTurn(id: "t-blocked-write", steps: [.tool(blockedWrite)], state: .complete)
        let blockedOnlySummary = OutcomeWorkSummary.resolve(turn: blockedOnlyTurn)
        #expect(blockedOnlySummary.refusals.count == 1)
        #expect(blockedOnlySummary.refusals[0].tone == .neutral)
        #expect(blockedOnlySummary.refusals[0].symbol == "hand.raised")
        #expect(blockedOnlySummary.refusals[0].message == "denied by user")
        #expect(blockedOnlySummary.failures.isEmpty)
        #expect(blockedOnlySummary.fileChanges == nil)
        #expect(blockedOnlySummary.routine == nil)

        // 2. Blocked write_file AND an independent real failed patch on the SAME path preserve both distinctly.
        let independentFailedPatch = Self.makePatchStep(
            id: "p-same-path-fail",
            path: "/repo/App/Protected.swift",
            added: 0,
            removed: 0,
            error: "old_string not found",
            status: .failed
        )
        let mixedTurn = AssistantTurn(
            id: "t-mixed-same-path",
            steps: [.tool(blockedWrite), independentFailedPatch],
            state: .complete
        )
        let mixedSummary = OutcomeWorkSummary.resolve(turn: mixedTurn)
        #expect(mixedSummary.refusals.count == 1)
        #expect(mixedSummary.refusals[0].message == "denied by user")
        #expect(mixedSummary.failures.count == 1)
        #expect(mixedSummary.failures[0].tone == .danger)
        #expect(mixedSummary.failures[0].detail == "old_string not found")
        #expect(mixedSummary.fileChanges == nil)
    }

    @Test func classifiesRefusalsAsNeutralAndRealExecutionErrorsAsDanger() throws {
        let blockedTool = ToolActivity(
            id: "tool-blocked",
            name: "terminal",
            result: "BLOCKED: rm -rf outside workspace is blocked by policy",
            status: .failed
        )
        let jsonRefusedTool = ToolActivity(
            id: "tool-json-refused",
            name: "terminal",
            result: #"{"status":"denied","reason":"Approval denied by user"}"#,
            status: .succeeded
        )
        let realTestFailure = ToolActivity(
            id: "tool-test-fail",
            name: "terminal",
            arguments: .object(["command": .string("swift test")]),
            result: #"{"exit_code":1,"output":"error: cannot find 'Foo' in scope\nTest Suite Failed"}"#,
            status: .failed
        )

        #expect({
            if case .refusal(let message) = OutcomeWorkSummary.classifyToolOutcome(blockedTool) {
                return message == "rm -rf outside workspace is blocked by policy"
            }
            return false
        }())
        #expect({
            if case .refusal(let message) = OutcomeWorkSummary.classifyToolOutcome(jsonRefusedTool) {
                return message == "Approval denied by user"
            }
            return false
        }())
        #expect({
            if case .failure(let exitCode, _) = OutcomeWorkSummary.classifyToolOutcome(realTestFailure) {
                return exitCode == 1
            }
            return false
        }())

        // Model fallback warning is operational, not a refusal or failure; safety refusal warning is neutral.
        var turn = AssistantTurn(
            id: "t-classify",
            steps: [.tool(blockedTool), .tool(jsonRefusedTool), .tool(realTestFailure)],
            state: .complete
        )
        turn.warning = "Model fallback: primary unavailable; using fallback.\n\nSafety refusal: cannot modify protected branch."

        let summary = OutcomeWorkSummary.resolve(turn: turn)
        #expect(summary.failures.count == 1)
        #expect(summary.failures[0].tone == .danger)
        #expect(summary.failures[0].exitCode == 1)
        #expect(summary.refusals.count == 3)
        #expect(summary.refusals.allSatisfy { $0.tone == .neutral && $0.symbol == "hand.raised" })
        #expect(!summary.refusals.contains { $0.message.contains("Model fallback") })
    }

    // MARK: - 0.6 s Turn Header Label Hold Hysteresis

    @Test func hysteresisHoldsTransientLabelsForAtLeastPointSixSecondsAndCoalescesRapidChanges() throws {
        var hysteresis = TurnHeaderHysteresis()
        #expect(hysteresis.minimumHold == 0.6)

        let t0 = Date(timeIntervalSince1970: 5_000)
        let first = hysteresis.propose("Thinking…", at: t0)
        #expect(first.displayed == "Thinking…")
        #expect(first.changed)
        #expect(first.pendingWait == nil)

        // Rapid step at +0.2 s is held; intermediate label is deferred.
        let at200ms = hysteresis.propose("Reading a file…", at: t0.addingTimeInterval(0.2))
        #expect(at200ms.displayed == "Thinking…")
        #expect(!at200ms.changed)
        #expect(abs((at200ms.pendingWait ?? 0) - 0.4) < 0.001)
        #expect(hysteresis.pendingLabel == "Reading a file…")

        // Another rapid step at +0.45 s coalesces the pending label (no flicker of "Reading a file…").
        let at450ms = hysteresis.propose("Running a command…", at: t0.addingTimeInterval(0.45))
        #expect(at450ms.displayed == "Thinking…")
        #expect(!at450ms.changed)
        #expect(abs((at450ms.pendingWait ?? 0) - 0.15) < 0.001)
        #expect(hysteresis.pendingLabel == "Running a command…")

        // Flush before 0.6 s keeps holding.
        let earlyFlushResult = hysteresis.flush(at: t0.addingTimeInterval(0.55))
        let earlyFlush = try #require(earlyFlushResult)
        #expect(earlyFlush.displayed == "Thinking…")
        #expect(!earlyFlush.changed)
        #expect(abs((earlyFlush.pendingWait ?? 0) - 0.05) < 0.001)

        // Flush at 0.6 s promotes only the latest coalesced label.
        let readyFlushResult = hysteresis.flush(at: t0.addingTimeInterval(0.6))
        let readyFlush = try #require(readyFlushResult)
        #expect(readyFlush.displayed == "Running a command…")
        #expect(readyFlush.changed)
        #expect(readyFlush.pendingWait == nil)
        #expect(hysteresis.pendingLabel == nil)
        #expect(hysteresis.flush(at: t0.addingTimeInterval(1.0)) == nil)
    }

    @Test func hysteresisCancelsPendingWhenRevertingAndAllowsImmediateTransitions() {
        var hysteresis = TurnHeaderHysteresis()
        let t0 = Date(timeIntervalSince1970: 6_000)
        hysteresis.propose("Thinking…", at: t0)
        hysteresis.propose("Searching files…", at: t0.addingTimeInterval(0.1))
        #expect(hysteresis.pendingLabel == "Searching files…")

        // Reverting back to the displayed label within 0.6 s drops the pending label.
        let reverted = hysteresis.propose("Thinking…", at: t0.addingTimeInterval(0.2))
        #expect(!reverted.changed)
        #expect(hysteresis.pendingLabel == nil)

        // Urgent transitions (streaming prose, waiting for approval, finish) bypass the 0.6 s hold immediately.
        let immediate = hysteresis.propose("Working · 2 tools", at: t0.addingTimeInterval(0.25), immediate: true)
        #expect(immediate.displayed == "Working · 2 tools")
        #expect(immediate.changed)
        #expect(immediate.pendingWait == nil)
    }

    // MARK: - Streaming-prose transition stops work-header motion

    @Test func streamingProseTransitionStopsHeaderShimmerImmediatelyAndSurvivesInterleavedStatusOrStopping() {
        let start = Date(timeIntervalSince1970: 10_000)
        var live = LiveTurn(id: "live-1", sessionID: "sess-1", startedAt: start)

        // Thinking before prose: shimmers, respects 0.6 s hold.
        let thinking = live.headerState(now: start.addingTimeInterval(12))
        #expect(thinking.phase == .working)
        #expect(thinking.shimmers)
        #expect(thinking.motion == .shimmer)
        #expect(!thinking.bypassesHold)
        #expect(thinking.displayTitle == "Thinking… · 12s")
        #expect(!live.isStreamingProse)

        // Stopping before prose arrives may still shimmer.
        let stoppingBeforeProse = live.headerState(isStopping: true, now: start.addingTimeInterval(12))
        #expect(stoppingBeforeProse.phase == .stopping)
        #expect(stoppingBeforeProse.shimmers)

        // Tool running: shimmers with active tool title.
        live.apply(SequencedTurnEvent(seq: 1, event: .toolStarted(id: "c1", name: "read_file", preview: "LiveTurn.swift", at: start.addingTimeInterval(13))))
        let running = live.headerState(now: start.addingTimeInterval(15))
        #expect(running.phase == .working)
        #expect(running.title == "Reading a file…")
        #expect(running.shimmers)

        // Tool finishes and reply prose begins streaming: header goes STILL immediately and bypasses hold.
        live.apply(SequencedTurnEvent(seq: 2, event: .toolFinished(id: "c1", name: "read_file", failed: false, duration: 2, resultPreview: "ok", at: start.addingTimeInterval(15))))
        live.apply(SequencedTurnEvent(seq: 3, event: .textDelta("Both delegate files are updated.")))
        #expect(live.isStreamingProse)

        let streaming = live.headerState(now: start.addingTimeInterval(16))
        #expect(streaming.phase == .streamingProse)
        #expect(streaming.title == "Working · 1 tool")
        #expect(streaming.motion == .still)
        #expect(!streaming.shimmers)
        #expect(streaming.bypassesHold)

        // Interleaved `.status("Working")` while prose is present updates label without restarting shimmer.
        live.apply(SequencedTurnEvent(seq: 4, event: .status("Working")))
        #expect(live.isStreamingProse)
        let interleavedStatus = live.headerState(now: start.addingTimeInterval(17))
        #expect(interleavedStatus.phase == .streamingProse)
        #expect(interleavedStatus.title == "Working")
        #expect(interleavedStatus.motion == .still)
        #expect(!interleavedStatus.shimmers)
        #expect(interleavedStatus.bypassesHold)

        // Stopping while prose is already streaming also stays still (no shimmer over incoming prose).
        let stoppingDuringProse = live.headerState(isStopping: true, now: start.addingTimeInterval(17))
        #expect(stoppingDuringProse.phase == .stopping)
        #expect(stoppingDuringProse.title == "Stopping…")
        #expect(stoppingDuringProse.motion == .still)
        #expect(!stoppingDuringProse.shimmers)
        #expect(stoppingDuringProse.bypassesHold)

        // Reduce Motion and Low Power Mode also keep working header still.
        let reduced = TurnHeaderState.resolve(
            turn: AssistantTurn(id: "rm", state: .streaming, startedAt: start),
            reduceMotion: true,
            now: start.addingTimeInterval(14)
        )
        #expect(reduced.phase == .working)
        #expect(reduced.motion == .still)
        #expect(!reduced.shimmers)

        let lowPower = TurnHeaderState.resolve(
            turn: AssistantTurn(id: "lp", state: .streaming, startedAt: start),
            lowPowerMode: true,
            now: start.addingTimeInterval(14)
        )
        #expect(lowPower.motion == .still)
        #expect(!lowPower.shimmers)
    }

    @Test func liveTurnApprovalStopsHeaderMotionAndSurfacesFirstInOutcomeSummary() throws {
        var live = LiveTurn(id: "live-app", sessionID: "sess-1")
        let req = ApprovalRequest(requestID: "apr-9", command: "git push origin main", description: nil, choices: [.once, .deny])
        live.apply(SequencedTurnEvent(seq: 1, event: .approvalRequested(req)))

        #expect(!live.isStreamingProse)
        let header = live.headerState()
        #expect(header.phase == .waitingForApproval)
        #expect(header.motion == .still)
        #expect(!header.shimmers)
        #expect(header.tone == .warning)
        #expect(header.bypassesHold)

        // Default `.unverified` fit keeps compact Review; confirmed layout enables inline Allow.
        let defaultSummary = live.outcomeSummary()
        let defaultDecision = try #require(defaultSummary.decision)
        #expect(defaultDecision.requestID == "apr-9")
        #expect(!defaultDecision.allowsInlineApproval)
        #expect(defaultDecision.presentation == .compactReview(.unverifiedLayoutFit))

        let confirmedSummary = live.outcomeSummary(
            inlineFit: .confirmedLayout(decodedText: "git push origin main", fitsWithoutTruncation: true, wrappedLineCount: 1)
        )
        let confirmedDecision = try #require(confirmedSummary.decision)
        #expect(confirmedDecision.requestID == "apr-9")
        #expect(confirmedDecision.allowsInlineApproval)
    }

    @Test func mediaOnlyPendingTextDoesNotCountAsStreamingProse() {
        var live = LiveTurn(id: "live-media", sessionID: "sess-1")
        live.apply(SequencedTurnEvent(seq: 1, event: .textDelta("MEDIA:/tmp/voice.ogg\n[[audio_as_voice]]")))
        #expect(!live.isStreamingProse)
        #expect(live.headerState().phase == .working)
        #expect(live.headerState().shimmers)
    }

    // MARK: - Unread Steer dashed indicator (no spinner) & SteerOutcome mapping

    @Test func unreadSteerUsesDashedBorderWithoutSpinnerAndRespectsSteerOutcome() {
        let waiting = SteerIndicatorState(phase: .unreadWaiting)
        #expect(waiting.borderStyle == .dashed(dash: 4, gap: 3, lineWidth: 1))
        #expect(!waiting.showsSpinner)
        #expect(waiting.isPending)
        #expect(!waiting.showsReadStep)
        #expect(!waiting.showsMissedRecovery)

        let carried = SteerIndicatorState(phase: .unreadCarriedOver)
        #expect(carried.borderStyle == .standardDashed)
        #expect(!carried.showsSpinner)
        #expect(carried.isPending)

        let read = SteerIndicatorState(phase: .read)
        #expect(read.borderStyle == .solid)
        #expect(!read.showsSpinner)
        #expect(!read.isPending)
        #expect(read.showsReadStep)
        #expect(!read.showsMissedRecovery)

        // `.missed` is reserved for steers confirmed unread after the turn ended without carry-over.
        let missed = SteerIndicatorState(phase: .missed)
        #expect(missed.borderStyle == .solid)
        #expect(!missed.showsSpinner)
        #expect(!missed.isPending)
        #expect(!missed.showsReadStep)
        #expect(missed.showsMissedRecovery)

        // SteerOutcome mapping: rejected -> .nextMessage (Up Next) and compacting queued -> .heldByHermes (tray)
        // must yield neither a missed recovery card nor an unread dashed bubble.
        let acceptedOutcome = SteerOutcome.steer(result: .object(["status": .string("queued")]), error: nil, compacting: false)
        let compactingOutcome = SteerOutcome.steer(result: .object(["status": .string("queued")]), error: nil, compacting: true)
        let rejectedOutcome = SteerOutcome.steer(result: .object(["status": .string("rejected")]), error: nil)
        let unknownOutcome = SteerOutcome.steer(result: nil, error: nil)

        #expect(acceptedOutcome == .accepted)
        #expect(compactingOutcome == .heldByHermes)
        #expect(rejectedOutcome == .nextMessage)
        #expect(unknownOutcome == .unknown)

        #expect(SteerIndicatorState.forOutcome(acceptedOutcome) == waiting)
        #expect(SteerIndicatorState.forOutcome(unknownOutcome) == waiting)
        #expect(SteerIndicatorState.forOutcome(compactingOutcome) == nil)
        #expect(SteerIndicatorState.forOutcome(rejectedOutcome) == nil)
        #expect(SteerIndicatorState.forOutcome(.redirected) == nil)
    }

    // MARK: - Tabular duration & collapsed summary formatting (including extreme bounds)

    @Test func tabularDurationFormatsFixedWidthDigitsAndClampsExtremeValuesWithoutTrapping() {
        #expect(WorkLine.tabularDuration(8, style: .compact) == "8s")
        #expect(WorkLine.tabularDuration(42, style: .compact) == "42s")
        #expect(WorkLine.tabularDuration(65, style: .compact) == "1m 05s")
        #expect(WorkLine.tabularDuration(3_900, style: .compact) == "1h 05m")

        #expect(WorkLine.tabularDuration(8, style: .livePadded) == "08s")
        #expect(WorkLine.tabularDuration(42, style: .livePadded) == "42s")

        #expect(WorkLine.tabularDuration(9, style: .clock) == "0:09")
        #expect(WorkLine.tabularDuration(18, style: .clock) == "0:18")
        #expect(WorkLine.tabularDuration(65, style: .clock) == "1:05")
        #expect(WorkLine.tabularDuration(3_723, style: .clock) == "1:02:03")

        // Negative, large negative finite, and non-finite inputs clamp cleanly to zero.
        for nonPositive in [-4.0, -1e30, -.greatestFiniteMagnitude, .nan, .infinity, -.infinity] {
            #expect(WorkLine.tabularDuration(nonPositive, style: .compact) == "0s")
            #expect(WorkLine.tabularDuration(nonPositive, style: .livePadded) == "00s")
            #expect(WorkLine.tabularDuration(nonPositive, style: .clock) == "0:00")
        }

        // Large positive finite values clamp safely to Int.max seconds without trapping.
        let padTwo: (Int) -> String = { value in value < 10 ? "0\(value)" : "\(value)" }
        let maxHours = Int.max / 3600
        let maxMinutes = (Int.max % 3600) / 60
        let maxSeconds = Int.max % 60
        let expectedMaxCompact = "\(maxHours)h \(padTwo(maxMinutes))m"
        let expectedMaxClock = "\(maxHours):\(padTwo(maxMinutes)):\(padTwo(maxSeconds))"
        for huge in [1e30, Double.greatestFiniteMagnitude, Double(Int.max)] {
            #expect(WorkLine.tabularDuration(huge, style: .compact) == expectedMaxCompact)
            #expect(WorkLine.tabularDuration(huge, style: .livePadded) == expectedMaxCompact)
            #expect(WorkLine.tabularDuration(huge, style: .clock) == expectedMaxClock)
        }

        // Helper with extreme or NaN durationSeconds never traps OutcomeWorkSummary.resolve.
        var hugeHelper = Helper(id: "h-huge", goal: "Huge duration", status: .completed)
        hugeHelper.durationSeconds = 1e30
        var nanHelper = Helper(id: "h-nan", goal: "NaN duration", status: .completed)
        nanHelper.durationSeconds = .nan
        let extremeSummary = OutcomeWorkSummary.resolve(
            turn: AssistantTurn(id: "t-extreme", state: .complete),
            helpers: [hugeHelper, nanHelper]
        )
        #expect(extremeSummary.routine?.formattedDuration == expectedMaxCompact)

        #expect(WorkLine.collapsedSummary(finishedHelpers: 1, routineSteps: 1, duration: 9) == "1 helper done · 1 step · 9s")
        #expect(WorkLine.collapsedSummary(finishedHelpers: 2, runningHelpers: 1, routineSteps: 3, duration: 18) == "1 running · 2 helpers done · 3 steps · 18s")
        #expect(WorkLine.collapsedSummary() == nil)
    }
}
