import Foundation
import Testing
@testable import HermesKit

/// Chat-scoped live Pin reference model, scope isolation, revision tracking, safety invariants,
/// and unavailable state transitions (`docs/widgets.md`, `docs/inspector.md`).
@Suite("PinnedWidgetRef")
struct PinnedWidgetRefTests {
    private let gatewayA = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
    private let gatewayB = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
    private let t0 = Date(timeIntervalSince1970: 1_760_600_000)
    private let t1 = Date(timeIntervalSince1970: 1_760_603_600)
    private let t2 = Date(timeIntervalSince1970: 1_760_607_200)

    private func exampleJSON(_ name: String) throws -> JSONValue {
        try #require(WidgetSpec.shared.examples().first { $0.name == name }?.json)
    }

    private func examplePayload(_ name: String) throws -> WidgetPayload {
        let result = WidgetReader.read(try exampleJSON(name))
        return try #require(result.payload)
    }

    private func setting(_ json: JSONValue, _ key: String, _ value: JSONValue) -> JSONValue {
        guard case .object(var object) = json else { return json }
        object[key] = value
        return .object(object)
    }

    private func makeRef(
        gatewayID: UUID? = nil,
        profileID: String? = nil,
        chatID: String = "chat_steps",
        turnID: String = "turn_4",
        widgetID: String = "w_steps001",
        savedRevision: Int = 1,
        savedAt: Date? = nil,
        lastCheckedAt: Date? = nil,
        latestRevision: Int? = 1,
        sourceKind: PinnedWidgetRef.SourceKind = .turn,
        sourceLabel: String = "Turn 4",
        title: String = "Steps this week",
        isPrivate: Bool = false,
        expiresAt: Date? = nil
    ) -> PinnedWidgetRef {
        PinnedWidgetRef(
            gatewayID: gatewayID ?? gatewayA,
            profileID: profileID,
            chatID: chatID,
            turnID: turnID,
            widgetID: widgetID,
            savedRevision: savedRevision,
            savedAt: savedAt ?? t0,
            lastCheckedAt: lastCheckedAt ?? t0,
            latestRevision: latestRevision,
            sourceKind: sourceKind,
            sourceLabel: sourceLabel,
            title: title,
            isPrivate: isPrivate,
            expiresAt: expiresAt
        )
    }

    // MARK: - Scope isolation & purging

    @Test func sameWidgetAndChatAcrossGatewaysNeverCollides() {
        let refA = makeRef(gatewayID: gatewayA, profileID: nil, chatID: "chat_1", turnID: "turn_4", widgetID: "w_steps001", title: "Steps on Studio Mac")
        let refB = makeRef(gatewayID: gatewayB, profileID: nil, chatID: "chat_1", turnID: "turn_4", widgetID: "w_steps001", title: "Steps on Mini")

        #expect(refA.key != refB.key)
        #expect(refA.id != refB.id)

        let pins = [PinnedWidgetRef]().pinning(refA).pinning(refB)
        #expect(pins.count == 2)
        #expect(pins.scoped(gatewayID: gatewayA, profileID: nil, chatID: "chat_1") == [refA])
        #expect(pins.scoped(gatewayID: gatewayB, profileID: nil, chatID: "chat_1") == [refB])
    }

    @Test func sameWidgetAndChatAcrossProfilesNeverCollides() {
        let defaultRef = makeRef(gatewayID: gatewayA, profileID: nil, chatID: "chat_1", widgetID: "w_steps001")
        let researchRef = makeRef(gatewayID: gatewayA, profileID: "research", chatID: "chat_1", widgetID: "w_steps001")
        let opsRef = makeRef(gatewayID: gatewayA, profileID: "ops", chatID: "chat_1", widgetID: "w_steps001")

        #expect(defaultRef.key != researchRef.key)
        #expect(researchRef.key != opsRef.key)

        let pins = [PinnedWidgetRef]().pinning(defaultRef).pinning(researchRef).pinning(opsRef)
        #expect(pins.count == 3)
        #expect(pins.scoped(gatewayID: gatewayA, profileID: nil, chatID: "chat_1") == [defaultRef])
        #expect(pins.scoped(gatewayID: gatewayA, profileID: "default", chatID: "chat_1") == [defaultRef])
        #expect(pins.scoped(gatewayID: gatewayA, profileID: "research", chatID: "chat_1") == [researchRef])
        #expect(pins.scoped(gatewayID: gatewayA, profileID: "ops", chatID: "chat_1") == [opsRef])
    }

    @Test func defaultProfileFormsNormalizeAndDeduplicateInPlace() {
        let nilProfile = makeRef(gatewayID: gatewayA, profileID: nil, savedRevision: 1)
        let explicitDefault = makeRef(gatewayID: gatewayA, profileID: "default", savedRevision: 1, latestRevision: 2)
        let blankProfile = makeRef(gatewayID: gatewayA, profileID: "   ", savedRevision: 1, latestRevision: 3)

        #expect(nilProfile.canonicalProfileID == "default")
        #expect(explicitDefault.canonicalProfileID == "default")
        #expect(blankProfile.canonicalProfileID == "default")
        #expect(nilProfile.key == explicitDefault.key)
        #expect(nilProfile.key == blankProfile.key)

        let pins = [PinnedWidgetRef]().pinning(nilProfile).pinning(explicitDefault).pinning(blankProfile)
        #expect(pins.count == 1)
        #expect(pins[0].latestRevision == 3)
    }

    @Test func pinsStayScopedToOwningChatAndAvoidDelimiterCollisions() {
        let chatOne = makeRef(chatID: "chat_1", widgetID: "w_steps001")
        let chatTwo = makeRef(chatID: "chat_2", widgetID: "w_steps001")
        let delimA = makeRef(chatID: "a|b", turnID: "t", widgetID: "c")
        let delimB = makeRef(chatID: "a", turnID: "b|t", widgetID: "c")

        #expect(chatOne.key != chatTwo.key)
        #expect(delimA.key != delimB.key)

        let pins = [chatOne, chatTwo, delimA, delimB]
        #expect(pins.scoped(gatewayID: gatewayA, profileID: nil, chatID: "chat_1") == [chatOne])
        #expect(pins.scoped(gatewayID: gatewayA, profileID: nil, chatID: "chat_2") == [chatTwo])
    }

    @Test func purgingByGatewayProfileAndChatRemovesOnlyMatchingRefs() {
        let aDefaultChat1 = makeRef(gatewayID: gatewayA, profileID: nil, chatID: "chat_1", widgetID: "w_one00001")
        let aResearchChat1 = makeRef(gatewayID: gatewayA, profileID: "research", chatID: "chat_1", widgetID: "w_one00001")
        let aDefaultChat2 = makeRef(gatewayID: gatewayA, profileID: nil, chatID: "chat_2", widgetID: "w_two00002")
        let bDefaultChat1 = makeRef(gatewayID: gatewayB, profileID: nil, chatID: "chat_1", widgetID: "w_one00001")
        let all = [aDefaultChat1, aResearchChat1, aDefaultChat2, bDefaultChat1]

        // Gateway removal purges all profiles and chats on gatewayA while leaving gatewayB intact.
        #expect(all.purging(gatewayID: gatewayA) == [bDefaultChat1])

        // Profile purge removes only gatewayA's research profile.
        #expect(all.purging(gatewayID: gatewayA, profileID: "research") == [aDefaultChat1, aDefaultChat2, bDefaultChat1])

        // Unscoped chatID purge removes every pin for chat_1.
        #expect(all.purging(chatID: "chat_1") == [aDefaultChat2])

        // Scoped chat purge removes only gatewayA + default + chat_1.
        #expect(all.purging(gatewayID: gatewayA, profileID: nil, chatID: "chat_1") == [aResearchChat1, aDefaultChat2, bDefaultChat1])

        // Gateway + chat purge removes chat_1 on gatewayA across profiles but keeps gatewayB's chat_1.
        #expect(all.purging(gatewayID: gatewayA, chatID: "chat_1") == [aDefaultChat2, bDefaultChat1])

        // Single-key unpin removes only that exact ref.
        #expect(all.unpinning(aDefaultChat1.key) == [aResearchChat1, aDefaultChat2, bDefaultChat1])
    }

    // MARK: - Revision tracking & freshness

    @Test func detectsRevisionUpdateFromRev1ToRev2AndPreservesSavedRevision() throws {
        let chartRev1 = try examplePayload("chart-2")
        let ref = try #require(PinnedWidgetRef.make(
            from: chartRev1,
            gatewayID: gatewayA,
            profileID: "research",
            chatID: "chat_installs",
            turnID: "turn_4",
            sourceKind: .turn,
            sourceLabel: "Turn 4",
            now: t0
        ))

        #expect(ref.savedRevision == 1)
        #expect(ref.latestRevision == 1)
        #expect(!ref.hasRevisionUpdate)

        let liveState = ref.evaluateState(PinnedWidgetCheck.from(payload: chartRev1, isOnline: true, now: t0))
        #expect(liveState == .live(revision: 1))
        #expect(liveState.isAvailable)
        #expect(liveState.showsLiveContent)
        #expect(!liveState.isUpdated)
        #expect(liveState.tone == .live)
        #expect(liveState.badgeText == "Live · rev 1")
        #expect(liveState.compactStatusText == "Live")
        #expect(liveState.recoveryAction == nil)
        #expect(liveState.unavailableSymbol == nil)

        // Newer revision arrives (rev 1 -> rev 2).
        let chartRev2JSON = setting(try exampleJSON("chart-2"), "rev", .number(2))
        let chartRev2 = try #require(WidgetReader.read(chartRev2JSON).payload)
        let checked = ref.reconciling(with: chartRev2, checkedAt: t1)

        #expect(checked.savedRevision == 1)
        #expect(checked.latestRevision == 2)
        #expect(checked.lastCheckedAt == t1)
        #expect(checked.hasRevisionUpdate)

        let updatedState = checked.evaluateState(PinnedWidgetCheck.from(payload: chartRev2, isOnline: true, now: t1))
        #expect(updatedState == .updated(savedRevision: 1, latestRevision: 2))
        #expect(updatedState.isAvailable)
        #expect(updatedState.showsLiveContent)
        #expect(updatedState.isUpdated)
        #expect(updatedState.tone == .updated)
        #expect(updatedState.badgeText == "Saved · Updated (rev 2)")
        #expect(updatedState.compactStatusText == "Updated")
        #expect(updatedState.recoveryAction == nil)

        // An out-of-order older revision never downgrades latestRevision.
        let downgraded = checked.recordingCheck(latestRevision: 1, checkedAt: t2)
        #expect(downgraded.latestRevision == 2)
    }

    // MARK: - Approval / decision pin refusal

    @Test func refusesApprovalAndDecisionWidgetsAndAcceptsPassiveWidgets() throws {
        // Explicit type-level policy.
        #expect(!PinnedWidgetRef.canPin(type: .approval))
        #expect(!PinnedWidgetRef.canPin(type: .choice))
        #expect(!PinnedWidgetRef.canPin(type: .form))
        #expect(!PinnedWidgetRef.canPin(type: .control))

        #expect(PinnedWidgetRef.canPin(type: .chart))
        #expect(PinnedWidgetRef.canPin(type: .agenda))
        #expect(PinnedWidgetRef.canPin(type: .metric))
        #expect(PinnedWidgetRef.canPin(type: .diff))
        #expect(PinnedWidgetRef.canPin(type: .list))
        #expect(PinnedWidgetRef.canPin(type: .table))
        #expect(PinnedWidgetRef.canPin(type: .sources))

        // Spec examples: approvals, choices, forms, controls, and stacks containing an approval are refused.
        for name in ["approval-1", "approval-2", "approval-3", "choice-1", "form-1", "control-1", "stack-2"] {
            let json = try exampleJSON(name)
            let payload = try examplePayload(name)
            #expect(!PinnedWidgetRef.canPin(json), "\(name) raw JSON must not be pinnable")
            #expect(!PinnedWidgetRef.canPin(payload), "\(name) payload must not be pinnable")
            #expect(PinnedWidgetRef.make(
                from: payload,
                gatewayID: gatewayA,
                chatID: "chat_1",
                turnID: "turn_1",
                sourceLabel: "Turn 1",
                now: t0
            ) == nil, "\(name) must never construct a PinnedWidgetRef")
        }

        // Eligible passive examples (including stacks with passive children only) succeed.
        for name in ["chart-1", "agenda-1", "metric-1", "diff-1", "stack-1", "stack-3"] {
            let json = try exampleJSON(name)
            let payload = try examplePayload(name)
            #expect(PinnedWidgetRef.canPin(json), "\(name) raw JSON should be pinnable")
            #expect(PinnedWidgetRef.canPin(payload), "\(name) payload should be pinnable")
            #expect(PinnedWidgetRef.make(
                from: payload,
                gatewayID: gatewayA,
                chatID: "chat_1",
                turnID: "turn_4",
                sourceLabel: "Turn 4",
                now: t0
            ) != nil)
        }
    }

    @Test func refusesCompareThatAsksToChooseAndKeepsReadOnlyComparesAndProgressWidgetsPinnable() throws {
        // compare-2 sends `answer` from its Go with button so the agent acts on the choice: a decision.
        let decision = try exampleJSON("compare-2")
        #expect(decision["choose"]?.boolValue == true)
        #expect(!PinnedWidgetRef.canPin(decision))
        let decisionPayload = try examplePayload("compare-2")
        #expect(!PinnedWidgetRef.canPin(decisionPayload))
        #expect(PinnedWidgetRef.make(
            from: decisionPayload,
            gatewayID: gatewayA,
            chatID: "chat_1",
            turnID: "turn_1",
            sourceLabel: "Turn 1",
            now: t0
        ) == nil)
        #expect(!PinnedWidgetCheck.from(payload: decisionPayload, now: t0).isEligible)

        // Any `choose` other than absent, null or false fails closed on the raw JSON path.
        let readOnly = try exampleJSON("compare-1")
        #expect(!PinnedWidgetRef.canPin(setting(readOnly, "choose", "yes")))
        #expect(!PinnedWidgetRef.canPin(setting(readOnly, "choose", 1)))
        #expect(PinnedWidgetRef.canPin(setting(readOnly, "choose", false)))
        #expect(PinnedWidgetRef.canPin(setting(readOnly, "choose", .null)))

        // A stack is refused when any child is a deciding compare, on both paths.
        let stack = try exampleJSON("stack-1")
        guard case .array(var children)? = stack["children"] else {
            Issue.record("stack-1 has no children")
            return
        }
        children.append(decision)
        let stackWithDecision = setting(stack, "children", .array(children))
        #expect(!PinnedWidgetRef.canPin(stackWithDecision))
        let stackPayload = try #require(WidgetReader.read(stackWithDecision).payload)
        #expect(!PinnedWidgetRef.canPin(stackPayload))

        // Read-only compares, checklists and flashcards stay pinnable: ticks and ratings are progress,
        // not a decision, and a pin never sends answers.
        for name in ["compare-1", "compare-3", "checklist-1", "flashcard-1", "stack-1"] {
            #expect(PinnedWidgetRef.canPin(try exampleJSON(name)), "\(name) raw JSON should be pinnable")
            #expect(PinnedWidgetRef.canPin(try examplePayload(name)), "\(name) payload should be pinnable")
        }
    }

    @Test func refusesPassivePayloadWithAuthenticatedOrDestructiveActionAndFailsClosedOnUnknownJSON() {
        let withAuthAction: JSONValue = [
            "type": "list",
            "rows": [
                ["id": "r1", "title": "Invoice", "actions": [
                    ["id": "pay", "label": "Pay", "requires": "authentication"],
                ]],
            ],
        ]
        let withDestructiveAction: JSONValue = [
            "type": "entity",
            "actions": [
                ["id": "delete_item", "label": "Delete", "style": "destructive", "confirm": ["title": "Delete?"]],
            ],
        ]
        let withUnknownRequires: JSONValue = [
            "type": "list",
            "rows": [
                ["id": "r1", "title": "Export", "actions": [
                    ["id": "export", "label": "Export", "requires": "passkey"],
                ]],
            ],
        ]
        let withUnknownAuth: JSONValue = [
            "type": "entity",
            "authentication": "biometric",
        ]
        let withBoolRequires: JSONValue = [
            "type": "list",
            "rows": [
                ["id": "r1", "title": "Export", "actions": [
                    ["id": "export", "label": "Export", "requires": true],
                ]],
            ],
        ]
        let withExplicitNoneAuth: JSONValue = [
            "type": "list",
            "authentication": "none",
            "rows": [
                ["id": "r1", "title": "Read", "actions": [
                    ["id": "open", "label": "Open", "requires": "none"],
                ]],
            ],
        ]
        let unknownType: JSONValue = ["type": "future_approval", "v": 1]
        let missingType: JSONValue = ["id": "w_unknown01"]
        let emptyStack: JSONValue = ["type": "stack", "children": []]

        #expect(!PinnedWidgetRef.canPin(withAuthAction))
        #expect(!PinnedWidgetRef.canPin(withDestructiveAction))
        #expect(!PinnedWidgetRef.canPin(withUnknownRequires))
        #expect(!PinnedWidgetRef.canPin(withUnknownAuth))
        #expect(!PinnedWidgetRef.canPin(withBoolRequires))
        #expect(PinnedWidgetRef.canPin(withExplicitNoneAuth))
        #expect(!PinnedWidgetRef.canPin(unknownType))
        #expect(!PinnedWidgetRef.canPin(missingType))
        #expect(!PinnedWidgetRef.canPin(emptyStack))
    }

    @Test func ineligibleLivePayloadNeverRendersLiveEvenIfRefExisted() throws {
        let approval = try examplePayload("approval-1")
        let ref = makeRef(widgetID: approval.id)
        let state = ref.evaluateState(PinnedWidgetCheck.from(payload: approval, isOnline: true, now: t1))

        #expect(state == .sourceMissing)
        #expect(!state.showsLiveContent)
        #expect(!state.allowsSourceReturn)
    }

    @Test func reconcilingIgnoresMismatchedWidgetIDIneligiblePayloadsAndOlderRevisionDowngrades() throws {
        let chartRev1 = try examplePayload("chart-2")
        let initial = try #require(PinnedWidgetRef.make(
            from: chartRev1,
            gatewayID: gatewayA,
            chatID: "chat_installs",
            turnID: "turn_4",
            sourceLabel: "Turn 4",
            now: t0
        ))

        // 1. Mismatched widgetID leaves ref completely untouched and fails live evaluation.
        let otherMetric = try examplePayload("metric-1")
        #expect(otherMetric.id != initial.widgetID)
        let afterWrongWidget = initial.reconciling(with: otherMetric, checkedAt: t1)
        #expect(afterWrongWidget == initial)
        #expect(initial.evaluateState(PinnedWidgetCheck.from(payload: otherMetric, isOnline: true, now: t1)) == .sourceMissing)

        // 2. Ineligible payload (even with matching widgetID and higher rev) is ignored.
        let matchingApprovalJSON = setting(setting(try exampleJSON("approval-1"), "id", .string(initial.widgetID)), "rev", .number(3))
        let matchingApproval = try #require(WidgetReader.read(matchingApprovalJSON).payload)
        let afterIneligible = initial.reconciling(with: matchingApproval, checkedAt: t1)
        #expect(afterIneligible == initial)
        #expect(afterIneligible.latestRevision == 1)

        // 3. Out-of-order older revision never downgrades privacy, restores title, or clobbers expiry.
        let expiryString = "2026-10-16T16:00:00Z"
        let expiryDate = try #require(WidgetClock.date(expiryString))
        let rev2PrivateJSON = setting(
            setting(
                setting(try exampleJSON("chart-2"), "rev", .number(2)),
                "sensitivity", .string("private")
            ),
            "expires_at", .string(expiryString)
        )
        let rev2Private = try #require(WidgetReader.read(rev2PrivateJSON).payload)
        let atRev2 = initial.reconciling(with: rev2Private, checkedAt: t1)
        #expect(atRev2.savedRevision == 1)
        #expect(atRev2.latestRevision == 2)
        #expect(atRev2.isPrivate)
        #expect(atRev2.title.isEmpty)
        #expect(atRev2.expiresAt == expiryDate)

        // Older normal rev 1 arrives out of order after rev 2 private.
        let afterStaleRev1 = atRev2.reconciling(with: chartRev1, checkedAt: t2)
        #expect(afterStaleRev1 == atRev2)
        #expect(afterStaleRev1.latestRevision == 2)
        #expect(afterStaleRev1.isPrivate)
        #expect(afterStaleRev1.title.isEmpty)
        #expect(afterStaleRev1.expiresAt == expiryDate)
        #expect(afterStaleRev1.lastCheckedAt == t1)
    }

    // MARK: - All 5 explicit unavailable states

    @Test func transitionsToOfflineNeverRenderingCachedPayloadAsLive() throws {
        let chart = try examplePayload("chart-2")
        let ref = makeRef(widgetID: chart.id, lastCheckedAt: t0)

        // Even when a cached payload is in memory, offline refuses to draw it as live.
        let offlineWithCache = ref.evaluateState(PinnedWidgetCheck.from(payload: chart, isOnline: false, now: t1))
        let offlineWithoutPayload = ref.evaluateState(PinnedWidgetCheck.from(payload: nil, isOnline: false, now: t1))

        #expect(offlineWithCache == .offline(lastCheckedAt: t0))
        #expect(offlineWithoutPayload == .offline(lastCheckedAt: t0))
        #expect(offlineWithCache.isUnavailable)
        #expect(!offlineWithCache.showsLiveContent)
        #expect(!offlineWithCache.allowsSourceReturn)
        #expect(offlineWithCache.tone == .caution)
        #expect(offlineWithCache.unavailableSymbol == "wifi.slash")
        #expect(offlineWithCache.badgeText == "Offline")
        #expect(offlineWithCache.compactStatusText == "Offline")
        #expect(offlineWithCache.recoveryAction == .retry)
        #expect(offlineWithCache.recoveryActionLabel == "Retry")

        // Coming back online recovers cleanly to live.
        let recovered = ref.evaluateState(PinnedWidgetCheck.from(payload: chart, isOnline: true, now: t1))
        #expect(recovered == .live(revision: 1))
    }

    @Test func transitionsToPrivateAndNeverPersistsOrExposesPrivateTitle() throws {
        // Spec example `chart-1` ("Resting heart rate") carries `"sensitivity": "private"`.
        let privateChart = try examplePayload("chart-1")
        let ref = try #require(PinnedWidgetRef.make(
            from: privateChart,
            gatewayID: gatewayA,
            chatID: "chat_health",
            turnID: "turn_2",
            sourceLabel: "Turn 2",
            now: t0
        ))

        // Private widget title is redacted on creation so storage never holds sensitive titles.
        #expect(ref.isPrivate)
        #expect(ref.title.isEmpty)

        // Direct initialization also strips private titles so callers cannot leak them into storage.
        let directPrivate = makeRef(title: "Private lab value", isPrivate: true)
        #expect(directPrivate.title.isEmpty)

        let state = ref.evaluateState(PinnedWidgetCheck.from(payload: privateChart, isOnline: true, now: t0))
        #expect(state == .privateContent)
        #expect(state.isUnavailable)
        #expect(!state.showsLiveContent)
        #expect(state.allowsSourceReturn)
        #expect(state.tone == .neutral)
        #expect(state.unavailableSymbol == "lock.fill")
        #expect(state.badgeText == "Private")
        #expect(state.unavailableTitle == "Private result hidden")
        #expect(state.unavailableDetail == "Open in source chat to view private data")
        #expect(state.recoveryAction == .openSource)
        #expect(state.recoveryActionLabel == "Open")
        #expect(ref.displayTitle(for: state) == "Private result hidden")

        // A pin that started normal and flipped to private on rev 2 also masks immediately.
        let flippedJSON = setting(setting(try exampleJSON("chart-2"), "rev", .number(2)), "sensitivity", .string("private"))
        let flippedPayload = try #require(WidgetReader.read(flippedJSON).payload)
        let normalRef = makeRef(widgetID: flippedPayload.id, title: "Installs", isPrivate: false)
        let flippedState = normalRef.evaluateState(PinnedWidgetCheck.from(payload: flippedPayload, isOnline: true, now: t1))
        #expect(flippedState == .privateContent)
        #expect(normalRef.displayTitle(for: flippedState) == "Private result hidden")
        #expect(normalRef.reconciling(with: flippedPayload, checkedAt: t1).title.isEmpty)
    }

    @Test func privateTitleCannotBeBypassedByMutationOrEncoding() throws {
        // Flipping isPrivate on a live ref immediately clears title in memory and encoded JSON.
        var mutatedToPrivate = makeRef(title: "Resting heart rate", isPrivate: false)
        mutatedToPrivate.isPrivate = true
        #expect(mutatedToPrivate.title.isEmpty)

        // Assigning title on an already-private ref is immediately stripped.
        mutatedToPrivate.title = "Leaked secret title"
        #expect(mutatedToPrivate.title.isEmpty)

        let encodedData = try JSONEncoder().encode(mutatedToPrivate)
        let encodedJSON = try #require(JSONSerialization.jsonObject(with: encodedData) as? [String: Any])
        #expect(encodedJSON["isPrivate"] as? Bool == true)
        #expect(encodedJSON["title"] as? String == "")

        // Decoding a private record carrying a legacy non-empty title strips it on load.
        let legacyPrivateJSON = """
        {
          "gatewayID": "\(gatewayA.uuidString)",
          "chatID": "chat_health",
          "turnID": "turn_2",
          "widgetID": "w_resthr1016",
          "savedRevision": 1,
          "savedAt": 0,
          "sourceKind": "turn",
          "sourceLabel": "Turn 2",
          "title": "Should never survive decode",
          "isPrivate": true
        }
        """
        let decoded = try JSONDecoder().decode(PinnedWidgetRef.self, from: Data(legacyPrivateJSON.utf8))
        #expect(decoded.isPrivate)
        #expect(decoded.title.isEmpty)
    }

    @Test func transitionsToSourceMissingWhenDeletedOrAbsentOnline() {
        let ref = makeRef()

        let deletedExplicitly = ref.evaluateState(PinnedWidgetCheck(isOnline: true, sourceExists: false, liveRevision: 1, now: t1))
        let absentOnline = ref.evaluateState(PinnedWidgetCheck.from(payload: nil, isOnline: true, now: t1))

        #expect(deletedExplicitly == .sourceMissing)
        #expect(absentOnline == .sourceMissing)
        #expect(absentOnline.isUnavailable)
        #expect(!absentOnline.showsLiveContent)
        #expect(!absentOnline.allowsSourceReturn)
        #expect(absentOnline.tone == .neutral)
        #expect(absentOnline.unavailableSymbol == "questionmark.circle")
        #expect(absentOnline.badgeText == "Source missing")
        #expect(absentOnline.unavailableTitle == "Source missing")
        #expect(absentOnline.unavailableDetail == "The original turn or widget was deleted")
        #expect(absentOnline.recoveryAction == .unpin)
        #expect(absentOnline.recoveryActionLabel == "Unpin")
    }

    @Test func transitionsToExpiredAtOrPastExpiryWindow() throws {
        let expiryString = "2026-10-16T16:00:00Z"
        let expiryDate = try #require(WidgetClock.date(expiryString))
        let beforeExpiry = expiryDate.addingTimeInterval(-60)
        let afterExpiry = expiryDate.addingTimeInterval(60)

        let expiringJSON = setting(try exampleJSON("chart-2"), "expires_at", .string(expiryString))
        let expiringPayload = try #require(WidgetReader.read(expiringJSON).payload)
        let ref = try #require(PinnedWidgetRef.make(
            from: expiringPayload,
            gatewayID: gatewayA,
            chatID: "chat_1",
            turnID: "turn_4",
            sourceLabel: "Turn 4",
            now: beforeExpiry
        ))

        // Before expiry: live.
        let live = ref.evaluateState(PinnedWidgetCheck.from(payload: expiringPayload, isOnline: true, now: beforeExpiry))
        #expect(live == .live(revision: 1))

        // Exactly at and past expiry: Pin expired.
        let atExpiry = ref.evaluateState(PinnedWidgetCheck.from(payload: expiringPayload, isOnline: true, now: expiryDate))
        let expired = ref.evaluateState(PinnedWidgetCheck.from(payload: expiringPayload, isOnline: true, now: afterExpiry))
        #expect(atExpiry == .expired(at: expiryDate))
        #expect(expired == .expired(at: expiryDate))
        #expect(expired.isUnavailable)
        #expect(!expired.showsLiveContent)
        #expect(!expired.allowsSourceReturn)
        #expect(expired.tone == .caution)
        #expect(expired.unavailableSymbol == "clock.badge.exclamationmark")
        #expect(expired.badgeText == "Pin expired")
        #expect(expired.unavailableTitle == "Pin expired")
        #expect(expired.unavailableDetail == "Revision window closed · Not refreshed")
        #expect(expired.recoveryAction == .unpin)
        #expect(expired.recoveryActionLabel == "Unpin")
    }

    @Test func transitionsToAccessRemovedWithHighestPrecedence() {
        let ref = makeRef(isPrivate: true, expiresAt: t0)

        // Access removed wins even when offline, expired, private, and source missing.
        let state = ref.evaluateState(PinnedWidgetCheck(
            hasAccess: false,
            isOnline: false,
            sourceExists: false,
            liveRevision: nil,
            isPrivate: true,
            expiresAt: t0,
            isExpired: true,
            now: t2
        ))

        #expect(state == .accessRemoved)
        #expect(state.isUnavailable)
        #expect(!state.showsLiveContent)
        #expect(!state.allowsSourceReturn)
        #expect(state.tone == .neutral)
        #expect(state.unavailableSymbol == "hand.raised")
        #expect(state.badgeText == "Access removed")
        #expect(state.unavailableTitle == "Access removed")
        #expect(state.unavailableDetail == "Gateway profile no longer grants access")
        #expect(state.recoveryAction == .unpin)
        #expect(state.recoveryActionLabel == "Unpin")
    }

    @Test func evaluatesPairwisePrecedenceEdgesResolutionExpiredAndEmptyTitleFallback() throws {
        let ref = makeRef(title: "", isPrivate: false, expiresAt: t0)

        // Source missing beats expired, private, and offline when access is still granted.
        #expect(ref.evaluateState(PinnedWidgetCheck(
            hasAccess: true,
            isOnline: false,
            sourceExists: false,
            liveRevision: nil,
            isPrivate: true,
            expiresAt: t0,
            isExpired: true,
            now: t2
        )) == .sourceMissing)

        // Expired beats private and offline when access is granted and source is not missing.
        #expect(ref.evaluateState(PinnedWidgetCheck(
            hasAccess: true,
            isOnline: false,
            sourceExists: true,
            liveRevision: 1,
            isPrivate: true,
            expiresAt: t0,
            isExpired: true,
            now: t2
        )) == .expired(at: t0))

        // Private beats offline when not expired and source is present.
        let nonExpiringPrivate = makeRef(title: "Hidden", isPrivate: true, expiresAt: nil)
        #expect(nonExpiringPrivate.evaluateState(PinnedWidgetCheck(
            hasAccess: true,
            isOnline: false,
            sourceExists: true,
            liveRevision: 1,
            isPrivate: true,
            now: t1
        )) == .privateContent)

        // Resolution state `.expired` expires a pin even without an `expires_at` timestamp.
        let resolvedExpiredJSON = setting(try exampleJSON("chart-2"), "resolution", [
            "state": "expired",
            "at": "2026-10-16T16:00:00Z",
        ])
        let resolvedExpiredPayload = try #require(WidgetReader.read(resolvedExpiredJSON).payload)
        let chartRef = makeRef(widgetID: resolvedExpiredPayload.id, title: "", isPrivate: false, expiresAt: nil)
        #expect(chartRef.evaluateState(PinnedWidgetCheck.from(payload: resolvedExpiredPayload, isOnline: true, now: t1)) == .expired(at: nil))

        // Empty non-private titles fall back to "Pinned widget" in live, updated, and offline states.
        #expect(chartRef.displayTitle(for: .live(revision: 1)) == "Pinned widget")
        #expect(chartRef.displayTitle(for: .updated(savedRevision: 1, latestRevision: 2)) == "Pinned widget")
        #expect(chartRef.displayTitle(for: .offline(lastCheckedAt: t0)) == "Pinned widget")
    }

    // MARK: - Jump to Source validation

    @Test func validatesJumpToSourceAcrossGatewayProfileChatTurnAndState() {
        let ref = makeRef(
            gatewayID: gatewayA,
            profileID: "research",
            chatID: "chat_steps",
            turnID: "turn_4",
            widgetID: "w_steps001",
            sourceKind: .diff,
            sourceLabel: "Turn 4"
        )
        let turns: Set<String> = ["turn_1", "turn_4", "turn_5"]

        // Exact match with live, updated, and private states allows return to source.
        for allowedState in [
            PinnedWidgetState.live(revision: 1),
            PinnedWidgetState.updated(savedRevision: 1, latestRevision: 2),
            PinnedWidgetState.privateContent,
        ] {
            let result = ref.validateSourceReturn(
                inGateway: gatewayA,
                profileID: "research",
                chatID: "chat_steps",
                availableTurnIDs: turns,
                state: allowedState
            )
            #expect(result == .valid(ref.sourceReturnTarget))
            let target = ref.sourceReturnTarget(
                inGateway: gatewayA,
                profileID: "research",
                chatID: "chat_steps",
                availableTurnIDs: turns,
                state: allowedState
            )
            #expect(target?.gatewayID == gatewayA)
            #expect(target?.canonicalProfileID == "research")
            #expect(target?.chatID == "chat_steps")
            #expect(target?.turnID == "turn_4")
            #expect(target?.sourceKind == .diff)
        }

        // Cross-gateway jump is refused.
        #expect(ref.validateSourceReturn(inGateway: gatewayB, profileID: "research", chatID: "chat_steps", availableTurnIDs: turns) == .gatewayMismatch)
        #expect(ref.sourceReturnTarget(inGateway: gatewayB, profileID: "research", chatID: "chat_steps", availableTurnIDs: turns) == nil)

        // Cross-profile jump is refused.
        #expect(ref.validateSourceReturn(inGateway: gatewayA, profileID: nil, chatID: "chat_steps", availableTurnIDs: turns) == .profileMismatch)
        #expect(ref.validateSourceReturn(inGateway: gatewayA, profileID: "ops", chatID: "chat_steps", availableTurnIDs: turns) == .profileMismatch)

        // Cross-chat jump is refused.
        #expect(ref.validateSourceReturn(inGateway: gatewayA, profileID: "research", chatID: "chat_other", availableTurnIDs: turns) == .chatMismatch)

        // Missing turn in the active chat is refused.
        #expect(ref.validateSourceReturn(inGateway: gatewayA, profileID: "research", chatID: "chat_steps", availableTurnIDs: ["turn_1", "turn_2"]) == .turnMissing)

        // Non-returnable unavailable states refuse jump even when scope matches.
        for blockedState in [
            PinnedWidgetState.offline(lastCheckedAt: t0),
            PinnedWidgetState.sourceMissing,
            PinnedWidgetState.expired(at: t1),
            PinnedWidgetState.accessRemoved,
        ] {
            #expect(ref.validateSourceReturn(
                inGateway: gatewayA,
                profileID: "research",
                chatID: "chat_steps",
                availableTurnIDs: turns,
                state: blockedState
            ) == .unavailable(blockedState))
        }

        // Direct target matching checks all four scope components.
        let target = ref.sourceReturnTarget
        #expect(target.matches(gatewayID: gatewayA, profileID: "research", chatID: "chat_steps", turnID: "turn_4"))
        #expect(!target.matches(gatewayID: gatewayB, profileID: "research", chatID: "chat_steps", turnID: "turn_4"))
        #expect(!target.matches(gatewayID: gatewayA, profileID: "ops", chatID: "chat_steps", turnID: "turn_4"))
        #expect(!target.matches(gatewayID: gatewayA, profileID: "research", chatID: "other", turnID: "turn_4"))
        #expect(!target.matches(gatewayID: gatewayA, profileID: "research", chatID: "chat_steps", turnID: "turn_9"))
        #expect(target.matches(gatewayID: gatewayA, profileID: "research", chatID: "chat_steps", availableTurnIDs: turns))
    }

    @Test func defaultProfileTargetMatchesNilAndDefaultEqually() {
        let ref = makeRef(gatewayID: gatewayA, profileID: nil, chatID: "chat_1", turnID: "turn_4", sourceKind: .boardCard, sourceLabel: "Board card")
        #expect(ref.sourceReturnTarget.matches(gatewayID: gatewayA, profileID: "default", chatID: "chat_1", turnID: "turn_4"))
        #expect(ref.sourceReturnTarget.matches(gatewayID: gatewayA, profileID: nil, chatID: "chat_1", turnID: "turn_4"))
        #expect(!ref.sourceReturnTarget.matches(gatewayID: gatewayA, profileID: "research", chatID: "chat_1", turnID: "turn_4"))
    }

    // MARK: - Codable & reference-only persistence

    @Test func codableRoundTripPersistsOnlyReferenceMetadataAndNeverPayloadsOrSecrets() throws {
        let original = makeRef(
            gatewayID: gatewayA,
            profileID: "research",
            chatID: "chat_steps",
            turnID: "turn_4",
            widgetID: "w_steps001",
            savedRevision: 1,
            savedAt: t0,
            lastCheckedAt: t1,
            latestRevision: 2,
            sourceKind: .boardCard,
            sourceLabel: "Board card",
            title: "Steps this week",
            isPrivate: false,
            expiresAt: t2
        )

        let encoder = JSONEncoder()
        let data = try encoder.encode(original)
        let decoded = try JSONDecoder().decode(PinnedWidgetRef.self, from: data)
        #expect(decoded == original)

        let jsonObject = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let allowedKeys: Set<String> = [
            "gatewayID", "profileID", "chatID", "turnID", "widgetID",
            "savedRevision", "savedAt", "lastCheckedAt", "latestRevision",
            "sourceKind", "sourceLabel", "title", "isPrivate", "expiresAt",
        ]
        #expect(Set(jsonObject.keys).isSubset(of: allowedKeys))
        #expect(jsonObject["payload"] == nil)
        #expect(jsonObject["json"] == nil)
        #expect(jsonObject["fallback_text"] == nil)
        #expect(jsonObject["secret"] == nil)
        #expect(jsonObject["token"] == nil)
        #expect(jsonObject["apiKey"] == nil)
    }

    @Test func decodingClampsNonPositiveRevisionsToOne() throws {
        let badRevisionJSON = """
        {
          "gatewayID": "\(gatewayA.uuidString)",
          "chatID": "chat_1",
          "turnID": "turn_1",
          "widgetID": "w_steps001",
          "savedRevision": 0,
          "savedAt": 0,
          "latestRevision": -3,
          "sourceKind": "turn",
          "sourceLabel": "Turn 1",
          "title": "Steps"
        }
        """
        let decoded = try JSONDecoder().decode(PinnedWidgetRef.self, from: Data(badRevisionJSON.utf8))
        #expect(decoded.savedRevision == 1)
        #expect(decoded.latestRevision == 1)
        #expect(!decoded.isPrivate)
    }
}
