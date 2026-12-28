import Foundation
import HermesKit
import Testing

/// Verified deep-return to exact change: typed internal destination binding,
/// strict ID-only resolution (zero title/fuzzy matching), scoped revalidation, edge states,
/// explicit checkpoint restore confirmation, anchor matching, and Reduce Motion behavior.
@Suite("Deep-return link and revalidator")
struct DeepReturnLinkTests {
    private let studioMacID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
    private let backupMacID = UUID(uuidString: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE")!
    private let fullCheckpointHash = "8a4f2c910b3e4d5f6a7c8e901234567890abcdef"
    private let otherCheckpointHash = "9b5e3d021c4f5a6b7c8d9e012345678901bcdef0"

    private var researcherScope: DeepReturnScope {
        DeepReturnScope(gatewayID: studioMacID, gatewayName: "Studio Mac", profile: "researcher")
    }

    private var sampleFiles: [DeepReturnAffectedFile] {
        [
            DeepReturnAffectedFile(path: "Sources/Sync/Reconnect.swift", added: 28, removed: 9, change: .modified),
            DeepReturnAffectedFile(path: "Tests/Sync/WakeTests.swift", added: 24, removed: 2, change: .created),
            DeepReturnAffectedFile(path: "Sources/Sync/Sync.swift", added: 12, removed: 0, change: .modified),
        ]
    }

    private func sampleTurn(
        id: String = "turn_4",
        number: Int? = 4,
        sessionID: String = "sess_deep_return",
        title: String? = "Wake reconnect backoff",
        isRunning: Bool = false,
        readable: Bool = true
    ) -> DeepReturnTurnSnapshot {
        DeepReturnTurnSnapshot(
            turnID: id,
            turnNumber: number,
            sessionID: sessionID,
            title: title,
            completedAt: Date(timeIntervalSince1970: 1_760_000_000),
            changedFiles: sampleFiles,
            isRunning: isRunning,
            isTranscriptReadable: readable
        )
    }

    private func sampleBoardCard(id: String = "t_d0000142", title: String = "Wake reconnect backoff") -> BoardCard {
        BoardCard(
            id: id,
            title: title,
            column: "review",
            assignee: "researcher",
            sessionID: "sess_deep_return",
            projectID: "p_4f2a9c1e"
        )
    }

    private func sampleChecks(prNumber: Int = 142) throws -> BoardChecks {
        let event = BoardEvent(
            id: 1,
            cardID: "t_d0000142",
            kind: "pr_acceptance",
            payload: .object([
                "ok": .bool(true),
                "classification": .string("success"),
                "pr_url": .string("https://github.com/example/hermes/pull/\(prNumber)"),
                "checks": .array([
                    .object(["name": .string("build"), "classification": .string("success")]),
                    .object(["name": .string("test"), "classification": .string("success")]),
                    .object(["name": .string("lint"), "classification": .string("success")]),
                ]),
            ])
        )
        return try #require(BoardChecks(event: event))
    }

    private func sampleCheckpoint(hash: String? = nil, message: String = "before patch") -> Checkpoint {
        Checkpoint(
            hash: hash ?? fullCheckpointHash,
            date: Date(timeIntervalSince1970: 1_759_999_940),
            message: message
        )
    }

    // MARK: - Destination construction & normalization

    @Test("Destination normalizes profile and optional IDs and round-trips through Codable")
    func destinationNormalizationAndCodable() throws {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: " @researcher ",
            sessionID: " sess_deep_return ",
            turnID: " turn_4 ",
            turnNumber: 4,
            target: .boardCard(id: "t_d0000142"),
            filePath: "Sources/Sync/Reconnect.swift",
            boardSlug: "hermes-app",
            boardProjectID: "p_4f2a9c1e",
            checkpointHash: "cp-8A4F2C910B3E4D5F6A7C8E901234567890ABCDEF"
        )
        #expect(link.profile == "researcher")
        #expect(link.sessionID == "sess_deep_return")
        #expect(link.turnID == "turn_4")
        #expect(link.boardCardID == "t_d0000142")
        #expect(link.checkpointHash == fullCheckpointHash)
        #expect(link.hasExplicitBoardCard)
        #expect(link.hasExplicitCheckpoint)
        #expect(link.hasExplicitExternalLinks)
        #expect(link.requiresBackendVerification)
        #expect(link.turnLabel == "Turn 4")
        #expect(link.backLabel == "Back to Turn 4")

        let data = try JSONEncoder().encode(link)
        let decoded = try JSONDecoder().decode(DeepReturnLink.self, from: data)
        #expect(decoded == link)
    }

    @Test("Short all-digit checkpoint hashes and empty IDs are rejected")
    func rejectsAmbiguousOrEmptyIDs() {
        #expect(DeepReturnLink.normalizeCheckpointHash("123456") == nil)
        #expect(DeepReturnLink.normalizeCheckpointHash("cp-12345") == nil)
        #expect(DeepReturnLink.normalizeCheckpointHash("not-hex!") == nil)
        #expect(DeepReturnLink.normalizeCheckpointHash("   ") == nil)
        #expect(DeepReturnLink.normalizeCheckpointHash("cp-8a4f2c") == "8a4f2c")
        #expect(DeepReturnLink.normalizeCheckpointHash(fullCheckpointHash) == fullCheckpointHash)

        let unlinked = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_1",
            turnID: "turn_2",
            target: .diff(filePath: "   "),
            boardCardID: "   ",
            checkpointHash: "123456"
        )
        #expect(unlinked.filePath == nil)
        #expect(unlinked.boardCardID == nil)
        #expect(unlinked.checkpointHash == nil)
        #expect(!unlinked.hasExplicitExternalLinks)
        #expect(!unlinked.requiresBackendVerification)
    }

    @Test("explicitBoardCardID extracts only a gateway task_id from kanban_create, never from prose")
    func explicitBoardCardIDFromTurn() {
        let proseOnly = AssistantTurn(
            id: "turn_prose",
            answer: "Updated Board card #142 (t_d0000142) — Wake reconnect backoff."
        )
        #expect(DeepReturnLink.explicitBoardCardID(from: proseOnly) == nil)

        let tool = ToolActivity(
            id: "call_1",
            name: "kanban_create",
            arguments: .object(["title": .string("Wake reconnect backoff")]),
            result: #"{"ok": true, "task_id": "t_d0000142", "status": "ready"}"#,
            status: .succeeded
        )
        let withKanbanTool = AssistantTurn(id: "turn_4", steps: [.tool(tool)], answer: "Created card.")
        #expect(DeepReturnLink.explicitBoardCardID(from: withKanbanTool) == "t_d0000142")
    }

    // MARK: - Verified full chain & no-link chain

    @Test("Verified chain links turn, diff, Inspector, explicit Board card, and explicit checkpoint")
    func verifiedFullChain() throws {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .diff(filePath: "Sources/Sync/Reconnect.swift"),
            boardCardID: "t_d0000142",
            boardSlug: "hermes-app",
            checkpointHash: fullCheckpointHash
        )
        let anchor = DeepReturnAnchor(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            scrollOffset: 418.5,
            focusedElementID: "turn-4-changes"
        )
        let cardLookup = DeepReturnRevalidator.matchBoardCard(
            explicitID: link.boardCardID,
            in: [sampleBoardCard()],
            checks: ["t_d0000142": try sampleChecks()],
            boardSlug: "hermes-app"
        )
        let checkpointLookup = DeepReturnRevalidator.matchCheckpoint(
            explicitHash: link.checkpointHash,
            in: [sampleCheckpoint()]
        )

        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            anchor: anchor,
            backend: .available,
            boardCard: cardLookup,
            checkpoint: checkpointLookup,
            gatewayOnline: true
        )

        guard case .verified(let chain) = outcome else {
            Issue.record("Expected verified chain, got \(outcome)")
            return
        }
        #expect(chain.kind == .linked)
        #expect(chain.revalidationBar.backTitle == "Back to Turn 4")
        #expect(chain.revalidationBar.badgeTitle == "Verified")
        #expect(chain.revalidationBar.badgeSymbol == "checkmark.shield.fill")
        #expect(chain.revalidationBar.scopeSubtitle == "Studio Mac · @researcher · Scroll & focus saved")
        #expect(chain.revalidationBar.anchor == anchor)
        #expect(chain.inspectorReview.focusedFilePath == "Sources/Sync/Reconnect.swift")
        #expect(chain.inspectorReview.totalAdded == 64)
        #expect(chain.inspectorReview.totalRemoved == 11)

        let boardCard = try #require(chain.boardCard)
        #expect(boardCard.id == "t_d0000142")
        #expect(boardCard.displayID == "#142")
        #expect(boardCard.statusLine == "Review · PR checks 3/3 passed · Verified ID")

        let checkpoint = try #require(chain.checkpoint)
        #expect(checkpoint.hash == fullCheckpointHash)
        #expect(checkpoint.shortHash == "cp-8a4f2c")

        let confirm = try #require(chain.restoreConfirmation)
        #expect(confirm.requiresExplicitConfirmation)
        #expect(confirm.isRestoreEnabled)
        #expect(confirm.disabledReason == nil)
        #expect(confirm.affectedFiles.count == 3)
        #expect(confirm.filesCreatedAfterStay)
        #expect(confirm.savesPreRollbackSnapshot)
        #expect(confirm.cancelTitle == "Cancel")
        #expect(confirm.confirmTitle == "Restore Files")
        #expect(confirm.warningSummary.contains("Later edits to these files are replaced."))
        #expect(confirm.warningSummary.contains("Files created after this checkpoint stay on disk."))
        #expect(confirm.warningSummary.contains("A pre-rollback snapshot is saved first."))
    }

    @Test("Turn without explicit Board card or checkpoint ID never joins by title or infers a checkpoint")
    func noLinkTurnNeverJoinsByTitleOrInfersCheckpoint() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_2",
            turnNumber: 2,
            target: .diff(filePath: "Sources/Sync/Backoff.swift")
        )
        // Decoy Board card with the exact same title as the turn and same sessionID.
        let decoyCard = sampleBoardCard(id: "t_dec00001", title: "Tighten backoff jitter")
        let decoyCheckpoint = sampleCheckpoint(message: "Tighten backoff jitter")

        // Strict ID-only matchers return .unlinked when explicit IDs are absent.
        #expect(DeepReturnRevalidator.matchBoardCard(explicitID: nil, in: [decoyCard]) == .unlinked)
        #expect(DeepReturnRevalidator.matchCheckpoint(explicitHash: nil, in: [decoyCheckpoint]) == .unlinked)

        // Even if a caller mistakenly passes verified lookups when the link has no explicit IDs,
        // the revalidator enforces the invariant and drops them.
        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(id: "turn_2", number: 2, title: "Tighten backoff jitter"),
            backend: .available,
            boardCard: .verified(DeepReturnBoardCardSummary(card: decoyCard)),
            checkpoint: .verified(DeepReturnCheckpointSummary(checkpoint: decoyCheckpoint)),
            gatewayOnline: true
        )

        guard case .verified(let chain) = outcome else {
            Issue.record("Expected verified no-link chain, got \(outcome)")
            return
        }
        #expect(chain.kind == .noExternalLinks)
        #expect(chain.boardCard == nil)
        #expect(chain.checkpoint == nil)
        #expect(chain.restoreConfirmation == nil)
        #expect(chain.footnote == "No linked Board card or checkpoint recorded for this turn.")
    }

    @Test("Ambiguous short checkpoint prefix is rejected rather than guessing")
    func ambiguousCheckpointPrefixRefused() {
        let first = Checkpoint(hash: "8a4f2c1111111111111111111111111111111111", date: nil, message: "before patch")
        let second = Checkpoint(hash: "8a4f2c2222222222222222222222222222222222", date: nil, message: "before write_file")
        #expect(DeepReturnRevalidator.matchCheckpoint(explicitHash: "cp-8a4f2c", in: [first, second]) == .pruned(hash: "8a4f2c"))
        // Full 40-char hash matches unambiguously.
        let exact = DeepReturnRevalidator.matchCheckpoint(explicitHash: first.hash, in: [first, second])
        if case .verified(let summary) = exact {
            #expect(summary.hash == first.hash)
        } else {
            Issue.record("Expected exact checkpoint match, got \(exact)")
        }
    }

    // MARK: - Edge states

    @Test("Deleted Board card (404) returns neutral missing card while preserving Turn diff access")
    func deletedBoardCardPreservesTurnDiffAccess() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .boardCard(id: "t_d0000142"),
            boardCardID: "t_d0000142",
            checkpointHash: fullCheckpointHash
        )
        // A decoy card with the exact same title does not satisfy the deleted explicit ID.
        let decoyCard = sampleBoardCard(id: "t_dec00999", title: "Wake reconnect backoff")
        let lookup = DeepReturnRevalidator.matchBoardCard(explicitID: link.boardCardID, in: [decoyCard])
        #expect(lookup == .deleted(cardID: "t_d0000142"))

        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            backend: .available,
            boardCard: lookup,
            checkpoint: DeepReturnRevalidator.matchCheckpoint(explicitHash: fullCheckpointHash, in: [sampleCheckpoint()]),
            gatewayOnline: true
        )

        guard case .missingBoardCard(let missing) = outcome else {
            Issue.record("Expected missingBoardCard, got \(outcome)")
            return
        }
        #expect(missing.cardID == "t_d0000142")
        #expect(missing.tone == .neutral)
        #expect(missing.symbol == "questionmark.circle")
        #expect(missing.preservesTurnDiffAccess)
        #expect(missing.turn.turnID == "turn_4")
        #expect(missing.inspectorReview.isAvailable)
        #expect(missing.returnActionTitle == "Turn 4")
        #expect(missing.checkpoint?.hash == fullCheckpointHash)
        #expect(missing.restoreConfirmation != nil)
    }

    @Test("classifyBoardError distinguishes deleted 404 from kanban plugin off 404 and 503 unavailable")
    func classifyBoardErrors() {
        let deleted = DeepReturnRevalidator.classifyBoardError(
            BackendClient.Failure.http(404, "task t_d0000142 not found"),
            cardID: "t_d0000142"
        )
        #expect(deleted == .deleted(cardID: "t_d0000142"))

        let pluginOff = DeepReturnRevalidator.classifyBoardError(
            BackendClient.Failure.http(404, "Plugin not found"),
            cardID: "t_d0000142"
        )
        if case .unavailable(let id, _) = pluginOff {
            #expect(id == "t_d0000142")
        } else {
            Issue.record("Expected plugin-off 404 to classify as unavailable, got \(pluginOff)")
        }

        let serverDown = DeepReturnRevalidator.classifyBoardError(
            BackendClient.Failure.http(503, "Service Unavailable"),
            cardID: "t_d0000142"
        )
        if case .unavailable(let id, _) = serverDown {
            #expect(id == "t_d0000142")
        } else {
            Issue.record("Expected 503 to classify as unavailable, got \(serverDown)")
        }
    }

    @Test("Profile mismatch returns neutral hand.raised refusal and never silently switches")
    func profileMismatchRefusal() {
        let opsLink = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "ops",
            sessionID: "sess_ops_turn",
            turnID: "turn_4",
            turnNumber: 4,
            target: .boardCard(id: "t_00000143"),
            boardCardID: "t_00000143"
        )

        let outcome = DeepReturnRevalidator.validate(
            link: opsLink,
            activeScope: researcherScope,
            turn: sampleTurn(sessionID: "sess_ops_turn"),
            backend: .available,
            boardCard: .verified(DeepReturnBoardCardSummary(card: sampleBoardCard(id: "t_00000143")))
        )

        guard case .refusedScopeMismatch(let refusal) = outcome else {
            Issue.record("Expected refusedScopeMismatch, got \(outcome)")
            return
        }
        #expect(refusal.kind == .profile)
        #expect(refusal.tone == .neutral)
        #expect(refusal.symbol == "hand.raised")
        #expect(!refusal.didSwitchSilently)
        #expect(!outcome.didSwitchScopeSilently)
        #expect(refusal.stayActionTitle == "Stay Here")
        #expect(refusal.switchActionTitle == "Switch to @ops")
        #expect(refusal.message.contains("Studio Mac · @ops"))
        #expect(refusal.message.contains("@researcher"))
        #expect(refusal.message.contains("Not opened."))
    }

    @Test("Gateway mismatch returns neutral refusal naming the requested gateway when known")
    func gatewayMismatchRefusal() {
        let otherGatewayLink = DeepReturnLink(
            gatewayID: backupMacID,
            profile: "ops",
            sessionID: "sess_remote",
            turnID: "turn_1",
            turnNumber: 1,
            target: .diff()
        )

        let outcome = DeepReturnRevalidator.validate(
            link: otherGatewayLink,
            activeScope: researcherScope,
            requestedGatewayName: "Mini Mac",
            canExplicitlySwitch: true,
            turn: sampleTurn(id: "turn_1", number: 1, sessionID: "sess_remote")
        )

        guard case .refusedScopeMismatch(let refusal) = outcome else {
            Issue.record("Expected refusedScopeMismatch, got \(outcome)")
            return
        }
        #expect(refusal.kind == .gatewayAndProfile)
        #expect(refusal.tone == .neutral)
        #expect(refusal.symbol == "hand.raised")
        #expect(!refusal.didSwitchSilently)
        #expect(refusal.switchActionTitle == "Switch to Mini Mac · @ops")
    }

    @Test("Backend unavailable returns caution wifi.slash with Retry while keeping Turn transcript readable")
    func backendUnavailableKeepsTranscriptReadable() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .boardCard(id: "t_d0000142"),
            boardCardID: "t_d0000142",
            checkpointHash: fullCheckpointHash
        )

        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(readable: true),
            backend: .unavailable(reason: "503 Service Unavailable"),
            gatewayOnline: false
        )

        guard case .backendUnavailable(let unavailable) = outcome else {
            Issue.record("Expected backendUnavailable, got \(outcome)")
            return
        }
        #expect(unavailable.tone == .caution)
        #expect(unavailable.symbol == "wifi.slash")
        #expect(unavailable.title == "Backend unavailable")
        #expect(unavailable.retryActionTitle == "Retry")
        #expect(unavailable.isTranscriptReadable)
        #expect(unavailable.preservesTurnDiffAccess)
        #expect(unavailable.turn?.turnID == "turn_4")
        #expect(unavailable.unverifiedBoardCardID == "t_d0000142")
        #expect(unavailable.unverifiedCheckpointHash == fullCheckpointHash)
        #expect(unavailable.message.contains("Turn 4 transcript is readable."))
    }

    @Test("Unlinked turn diff stays verifiable even when Bot Mode backend is unavailable")
    func unlinkedTurnDiffWorksWithoutBackend() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_2",
            turnNumber: 2,
            target: .diff(filePath: "Sources/Sync/Reconnect.swift")
        )
        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(id: "turn_2", number: 2),
            backend: .unavailable(reason: "Bot Mode off"),
            gatewayOnline: true
        )
        guard case .verified(let chain) = outcome else {
            Issue.record("Expected local turn diff without backend links to verify, got \(outcome)")
            return
        }
        #expect(chain.kind == .noExternalLinks)
        #expect(chain.inspectorReview.isAvailable)
    }

    // MARK: - Checkpoint restore confirmation & disabled states

    @Test("Checkpoint restore confirmation is disabled while turn runs or gateway is offline")
    func checkpointRestoreDisabledWhileRunningOrOffline() throws {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .checkpoint(hash: fullCheckpointHash),
            checkpointHash: fullCheckpointHash
        )
        let cpLookup = DeepReturnRevalidator.matchCheckpoint(explicitHash: fullCheckpointHash, in: [sampleCheckpoint()])

        let runningOutcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(isRunning: true),
            backend: .available,
            checkpoint: cpLookup,
            gatewayOnline: true
        )
        guard case .verified(let runningChain) = runningOutcome else {
            Issue.record("Expected verified chain while running, got \(runningOutcome)")
            return
        }
        let runningConfirm = try #require(runningChain.restoreConfirmation)
        #expect(!runningConfirm.isRestoreEnabled)
        #expect(runningConfirm.requiresExplicitConfirmation)
        if case .disabledTurnRunning = runningConfirm.availability {} else {
            Issue.record("Expected disabledTurnRunning, got \(runningConfirm.availability)")
        }

        let offlineOutcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(isRunning: false),
            backend: .available,
            checkpoint: cpLookup,
            gatewayOnline: false
        )
        guard case .verified(let offlineChain) = offlineOutcome else {
            Issue.record("Expected verified chain while offline, got \(offlineOutcome)")
            return
        }
        let offlineConfirm = try #require(offlineChain.restoreConfirmation)
        #expect(!offlineConfirm.isRestoreEnabled)
        if case .disabledGatewayOffline = offlineConfirm.availability {} else {
            Issue.record("Expected disabledGatewayOffline, got \(offlineConfirm.availability)")
        }
    }

    // MARK: - Anchor matching & Reduce Motion

    @Test("Anchor only attaches to the revalidation bar when gateway, profile, chat, and turn match")
    func anchorScopeMatching() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .diff()
        )
        let foreignAnchor = DeepReturnAnchor(
            gatewayID: studioMacID,
            profile: "ops",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            scrollOffset: 200,
            focusedElementID: "turn-4"
        )
        let bar = DeepReturnRevalidationBar(scope: researcherScope, link: link, anchor: foreignAnchor)
        #expect(bar.anchor == nil)
        #expect(bar.scopeSubtitle == "Studio Mac · @researcher")
    }

    @Test("Reduce Motion and Low Power Mode snap navigation at 0 ms with zero scroll flight and one announcement")
    func reduceMotionAndLowPowerMode() {
        let normal = DeepReturnNavigationBehavior.forEnvironment(reduceMotion: false, lowPowerMode: false, turnNumber: 4)
        #expect(!normal.isInstant)
        #expect(normal.allowsScrollFlight)
        #expect(normal.announcesOnceForVoiceOver)
        #expect(normal.voiceOverAnnouncement == "Returned to Turn 4")

        let reduced = DeepReturnNavigationBehavior.forEnvironment(reduceMotion: true, lowPowerMode: false, turnNumber: 4)
        #expect(reduced.isInstant)
        #expect(reduced.durationMilliseconds == 0)
        #expect(!reduced.allowsScrollFlight)
        #expect(reduced.announcesOnceForVoiceOver)
        #expect(reduced.voiceOverAnnouncement == "Returned to Turn 4")

        let lowPower = DeepReturnNavigationBehavior.forEnvironment(reduceMotion: false, lowPowerMode: true, turnNumber: nil)
        #expect(lowPower.isInstant)
        #expect(lowPower.durationMilliseconds == 0)
        #expect(!lowPower.allowsScrollFlight)
        #expect(lowPower.voiceOverAnnouncement == "Returned to source turn")
    }

    // MARK: - Async live revalidation

    @Test("Async revalidator refuses scope mismatch before issuing any backend calls")
    func asyncScopeMismatchIssuesZeroCalls() async {
        actor Probe {
            var boardCalls = 0
            var checkpointCalls = 0
            func hitBoard() { boardCalls += 1 }
            func hitCheckpoints() { checkpointCalls += 1 }
        }
        let probe = Probe()
        let opsLink = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "ops",
            sessionID: "sess_ops",
            turnID: "turn_4",
            turnNumber: 4,
            target: .boardCard(id: "t_d0000142"),
            boardCardID: "t_d0000142",
            checkpointHash: fullCheckpointHash
        )

        let outcome = await DeepReturnRevalidator.revalidate(
            link: opsLink,
            activeScope: researcherScope,
            turn: sampleTurn(sessionID: "sess_ops"),
            fetchBoardCard: { _, _ in
                await probe.hitBoard()
                return BoardCardDetail(card: BoardCard(id: "t_d0000142", title: "X", column: "review"))
            },
            fetchCheckpointList: {
                await probe.hitCheckpoints()
                return CheckpointList(enabled: true, checkpoints: [])
            }
        )

        guard case .refusedScopeMismatch = outcome else {
            Issue.record("Expected refusedScopeMismatch, got \(outcome)")
            return
        }
        #expect(await probe.boardCalls == 0)
        #expect(await probe.checkpointCalls == 0)
    }

    @Test("Async revalidator resolves linked Board card, checkpoint diff, 404 deletion, and 503 unavailable")
    func asyncLiveRevalidationMatrix() async throws {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .boardCard(id: "t_d0000142"),
            boardCardID: "t_d0000142",
            boardSlug: "hermes-app",
            checkpointHash: "cp-8a4f2c"
        )
        let cardDetail = BoardCardDetail(card: sampleBoardCard(), events: [
            BoardEvent(id: 1, cardID: "t_d0000142", kind: "pr_acceptance", payload: .object([
                "ok": .bool(true),
                "classification": .string("success"),
                "pr_url": .string("https://github.com/example/hermes/pull/142"),
                "checks": .array([
                    .object(["name": .string("build"), "classification": .string("success")]),
                ]),
            ])),
        ])
        let cpList = CheckpointList(enabled: true, checkpoints: [
            sampleCheckpoint(hash: fullCheckpointHash),
            sampleCheckpoint(hash: otherCheckpointHash),
        ])
        let cpDiff = CheckpointDiff(
            files: [CheckpointFileChange(path: "Sources/Sync/Reconnect.swift", added: 28, removed: 9, change: .modified)],
            added: 28,
            removed: 9,
            isShortened: false
        )

        // 1. Happy path: verified full chain with unique short checkpoint prefix resolving to full hash.
        let verified = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            fetchBoardCard: { _, _ in cardDetail },
            fetchCheckpointList: { cpList },
            fetchCheckpointDiff: { _ in cpDiff }
        )
        guard case .verified(let chain) = verified else {
            Issue.record("Expected verified, got \(verified)")
            return
        }
        #expect(chain.boardCard?.id == "t_d0000142")
        #expect(chain.checkpoint?.hash == fullCheckpointHash)
        #expect(chain.restoreConfirmation?.affectedFiles.map(\.path) == ["Sources/Sync/Reconnect.swift"])

        // 2. Deleted Board card (404) preserves Turn 4 diff and verified checkpoint.
        let deleted = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            fetchBoardCard: { _, _ in throw BackendClient.Failure.http(404, "task t_d0000142 not found") },
            fetchCheckpointList: { cpList },
            fetchCheckpointDiff: { _ in cpDiff }
        )
        guard case .missingBoardCard(let missing) = deleted else {
            Issue.record("Expected missingBoardCard on 404, got \(deleted)")
            return
        }
        #expect(missing.preservesTurnDiffAccess)
        #expect(missing.checkpoint?.hash == fullCheckpointHash)

        // 3. Backend 503 returns caution backendUnavailable while preserving readable transcript.
        let unavailable = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(readable: true),
            fetchBoardCard: { _, _ in throw BackendClient.Failure.http(503, "Service Unavailable") },
            fetchCheckpointList: { cpList }
        )
        guard case .backendUnavailable(let down) = unavailable else {
            Issue.record("Expected backendUnavailable on 503, got \(unavailable)")
            return
        }
        #expect(down.tone == .caution)
        #expect(down.isTranscriptReadable)
        #expect(down.preservesTurnDiffAccess)
    }

    @Test("Async revalidator issues zero Board or checkpoint queries for an unlinked turn")
    func asyncUnlinkedTurnIssuesZeroExternalCalls() async {
        actor Probe {
            var called = false
            func mark() { called = true }
        }
        let probe = Probe()
        let unlinked = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_2",
            turnNumber: 2,
            target: .diff()
        )
        let outcome = await DeepReturnRevalidator.revalidate(
            link: unlinked,
            activeScope: researcherScope,
            turn: sampleTurn(id: "turn_2", number: 2),
            fetchBoardCard: { _, _ in
                await probe.mark()
                return BoardCardDetail(card: BoardCard(id: "t_unexpected", title: "Decoy", column: "ready"))
            },
            fetchCheckpointList: {
                await probe.mark()
                return CheckpointList(enabled: true, checkpoints: [])
            }
        )
        guard case .verified(let chain) = outcome else {
            Issue.record("Expected verified no-link chain, got \(outcome)")
            return
        }
        #expect(chain.kind == .noExternalLinks)
        #expect(await probe.called == false)
    }

    // MARK: - Checkpoint error classification, pruned checkpoints, missing turns

    @Test("classifyCheckpointError marks only checkpoint-specific refusals as pruned")
    func checkpointErrorClassification() {
        let hash = fullCheckpointHash
        // Hermes's own wording for a gone checkpoint.
        #expect(DeepReturnRevalidator.classifyCheckpointError(
            GatewayRPCError(code: 4001, message: "invalid_checkpoint"), hash: hash) == .pruned(hash: hash))
        #expect(DeepReturnRevalidator.classifyCheckpointError(
            GatewayRPCError(code: 5022, message: "Checkpoint '8a4f2c' not found"), hash: hash) == .pruned(hash: hash))
        #expect(DeepReturnRevalidator.classifyCheckpointError(
            CheckpointFailure.refused("That checkpoint is gone. Hermes may have pruned it."), hash: hash) == .pruned(hash: hash))

        // A session that's gone is never a pruned checkpoint: 4001 legacy, 4001 not_found, 4007.
        let sessionGone: [GatewayRPCError] = [
            GatewayRPCError(code: 4001, message: "session not found"),
            GatewayRPCError(code: 4001, message: "not_found", data: .object(["reason": .string("not_found")])),
            GatewayRPCError(code: 4007, message: "session not found"),
        ]
        for error in sessionGone {
            #expect(DeepReturnRevalidator.isSessionNotFoundError(error))
            let lookup = DeepReturnRevalidator.classifyCheckpointError(error, hash: hash)
            guard case .unavailable(let gotHash, let reason) = lookup else {
                Issue.record("Expected unavailable for \(error), got \(lookup)")
                continue
            }
            #expect(gotHash == hash)
            #expect(reason == "This chat's live session ended on the gateway. Retry to reconnect it.")
        }

        // 4014 "hash required" is a request problem, not a pruned checkpoint.
        if case .pruned = DeepReturnRevalidator.classifyCheckpointError(GatewayRPCError(code: 4014, message: "hash required"), hash: hash) {
            Issue.record("4014 must not read as pruned")
        }
        // A 5020 failure stays unavailable with Hermes's message.
        #expect(DeepReturnRevalidator.classifyCheckpointError(
            GatewayRPCError(code: 5020, message: "disk full"), hash: hash) == .unavailable(hash: hash, reason: "disk full"))
        // Non-RPC errors (offline) stay unavailable with no reason.
        #expect(DeepReturnRevalidator.classifyCheckpointError(URLError(.notConnectedToInternet), hash: hash)
            == .unavailable(hash: hash, reason: nil))
    }

    @Test("Profile refusals are scope refusals worded plainly, never a raw code or a pruned checkpoint")
    func checkpointScopeRefusal() {
        let byReason = GatewayRPCError(code: 4001, message: "refused", data: .object(["reason": .string("permission_denied")]))
        let byMessage = GatewayRPCError(code: 4001, message: "profile_mismatch")
        #expect(DeepReturnRevalidator.isScopeRefusalError(byReason))
        #expect(DeepReturnRevalidator.isScopeRefusalError(byMessage))
        #expect(!DeepReturnRevalidator.isScopeRefusalError(GatewayRPCError(code: 4001, message: "session not found")))
        #expect(!DeepReturnRevalidator.isScopeRefusalError(URLError(.timedOut)))
        #expect(!DeepReturnRevalidator.isSessionNotFoundError(byReason))
        for error in [byReason, byMessage] {
            let lookup = DeepReturnRevalidator.classifyCheckpointError(error, hash: fullCheckpointHash)
            #expect(lookup == .unavailable(hash: fullCheckpointHash, reason: "This chat's checkpoints belong to another profile."))
        }
    }

    @Test("Async revalidator keeps a session-not-found checkpoint list unverified, never pruned")
    func asyncSessionNotFoundIsUnavailable() async {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .checkpoint(hash: fullCheckpointHash),
            checkpointHash: fullCheckpointHash
        )
        let outcome = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            fetchCheckpointList: { throw GatewayRPCError(code: 4001, message: "session not found") }
        )
        guard case .backendUnavailable(let down) = outcome else {
            Issue.record("Expected backendUnavailable, got \(outcome)")
            return
        }
        #expect(down.retryActionTitle == "Retry")
        #expect(down.unverifiedCheckpointHash == fullCheckpointHash)
        #expect(down.reason?.contains("4001") == false)
        #expect(down.preservesTurnDiffAccess)
    }

    @Test("A pruned explicit checkpoint stays a linked chain with a footnote naming it as gone")
    func prunedCheckpointFootnote() async {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "turn_4",
            turnNumber: 4,
            target: .checkpoint(hash: fullCheckpointHash),
            checkpointHash: fullCheckpointHash
        )
        // The list loads but no longer holds the explicit hash (pruned past Hermes's limits).
        let list = CheckpointList(enabled: true, checkpoints: [sampleCheckpoint(hash: otherCheckpointHash)])
        let outcome = await DeepReturnRevalidator.revalidate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(),
            fetchCheckpointList: { list }
        )
        guard case .verified(let chain) = outcome else {
            Issue.record("Expected verified chain with a pruned checkpoint, got \(outcome)")
            return
        }
        #expect(chain.kind == .linked)
        #expect(chain.checkpoint == nil)
        #expect(chain.restoreConfirmation == nil)
        #expect(chain.prunedCheckpointHash == fullCheckpointHash)
        #expect(chain.footnote == "Checkpoint cp-8a4f2c is no longer on Studio Mac. The turn diff is still available.")
        #expect(chain.inspectorReview.isAvailable)
    }

    @Test("A turn ID missing from the chat is a neutral missing turn, never a title match")
    func missingTurnNeverMatchesByTitle() {
        let link = DeepReturnLink(
            gatewayID: studioMacID,
            profile: "researcher",
            sessionID: "sess_deep_return",
            turnID: "tm999",
            turnNumber: 9,
            target: .diff()
        )
        // Same title and session, different turn ID: never joined.
        let outcome = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(id: "tm4", number: 4, title: "Wake reconnect backoff")
        )
        guard case .missingTurn(let missing) = outcome else {
            Issue.record("Expected missingTurn, got \(outcome)")
            return
        }
        #expect(missing.tone == .neutral)
        #expect(missing.title == "Turn 9 is unavailable")
        #expect(missing.message == "That turn isn't in this chat on Studio Mac.")

        // Same turn ID in another session is not the linked turn either.
        let otherSession = DeepReturnRevalidator.validate(
            link: link,
            activeScope: researcherScope,
            turn: sampleTurn(id: "tm999", number: 9, sessionID: "sess_other")
        )
        if case .missingTurn = otherSession {} else {
            Issue.record("Expected missingTurn for another session, got \(otherSession)")
        }
    }
}
