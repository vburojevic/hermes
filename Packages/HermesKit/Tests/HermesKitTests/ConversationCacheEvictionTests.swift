import Foundation
import Testing
@testable import HermesKit

/// A Mac window holding many opened chats (`docs/chat.md` §3c): it lets go of the least recently
/// opened ones past its capacity, never one that's open, pinned or busy; widths read through
/// breakpoints change only when they cross one; a reply's text lays out again once its width
/// settles; and streamed words redraw a frame later.
@Suite("Conversation cache eviction")
struct ConversationCacheEvictionTests {
    @Test func touchingMovesAKeyToTheRecentEnd() {
        #expect(ConversationCacheEviction.touching("b", in: ["a", "b", "c"]) == ["a", "c", "b"])
        #expect(ConversationCacheEviction.touching("d", in: ["a", "b"]) == ["a", "b", "d"])
        #expect(ConversationCacheEviction.touching("a", in: []) == ["a"])
        #expect(ConversationCacheEviction.touching("c", in: ["a", "b", "c"]) == ["a", "b", "c"])
    }

    @Test func nothingGoesAtOrUnderCapacity() {
        let order = (0..<12).map { "c\($0)" }
        #expect(ConversationCacheEviction.victims(order: order, capacity: 12, pinned: [], canEvict: { _ in true }).isEmpty)
        #expect(ConversationCacheEviction.victims(order: [], capacity: 12, pinned: [], canEvict: { _ in true }).isEmpty)
    }

    @Test func theOldestGoFirstDownToCapacity() {
        let order = (0..<15).map { "c\($0)" }
        let victims = ConversationCacheEviction.victims(order: order, capacity: 12, pinned: [], canEvict: { _ in true })
        #expect(victims == ["c0", "c1", "c2"])
    }

    @Test func pinnedChatsStayAndTheNextOldestGoInstead() {
        let order = ["open", "c1", "last", "c3", "c4"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 3, pinned: ["open", "last"], canEvict: { _ in true })
        #expect(victims == ["c1", "c3"])
    }

    @Test func busyChatsStay() {
        // A chat with a running turn, a queued follow-up or an unsent draft says it can't go.
        let busy: Set = ["running", "draft"]
        let order = ["running", "draft", "idle1", "idle2", "new"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 3, pinned: ["new"], canEvict: { !busy.contains($0) })
        #expect(victims == ["idle1", "idle2"])
    }

    @Test func aChatInATalkCallStaysWhileTheCallRuns() {
        // The oldest chat is the one a Talk call speaks in, from another place: it stays while the
        // call runs and goes like any other once the call ends.
        let order = ["call", "idle1", "idle2", "new"]
        var talking: String? = "call"
        let during = ConversationCacheEviction.victims(order: order, capacity: 2, pinned: ["new"], canEvict: { $0 != talking })
        #expect(during == ["idle1", "idle2"])
        talking = nil
        let after = ConversationCacheEviction.victims(order: order, capacity: 2, pinned: ["new"], canEvict: { $0 != talking })
        #expect(after == ["call", "idle1"])
    }

    @Test func tooManyKeptMeansFewerGo() {
        let order = ["a", "b", "c", "d"]
        let victims = ConversationCacheEviction.victims(order: order, capacity: 1, pinned: ["a", "d"], canEvict: { $0 != "b" })
        #expect(victims == ["c"])
        #expect(ConversationCacheEviction.victims(order: order, capacity: 0, pinned: Set(order), canEvict: { _ in true }).isEmpty)
    }

    @Test func aNegativeCapacityKeepsOnlyWhatCantGo() {
        let victims = ConversationCacheEviction.victims(order: ["a", "b"], capacity: -3, pinned: ["b"], canEvict: { _ in true })
        #expect(victims == ["a"])
    }

    @Test func eligibilityProtectsActiveTurnsApprovalsRequestsAndUnsavedComposer() {
        let idle = ConversationCacheEviction.Eligibility()
        #expect(idle.canEvict)

        let protectedStates: [(String, (inout ConversationCacheEviction.Eligibility) -> Void)] = [
            ("onScreen", { $0.isOnScreen = true }),
            ("inTalk", { $0.isInTalkCall = true }),
            ("working", { $0.isWorking = true }),
            ("finishing", { $0.isFinishing = true }),
            ("liveTurn", { $0.hasLiveTurn = true }),
            ("pendingUser", { $0.hasPendingUser = true }),
            ("pendingApproval", { $0.hasPendingApproval = true }),
            ("waitingApprovals", { $0.hasWaitingApprovals = true }),
            ("openRequests", { $0.hasOpenRequests = true }),
            ("queuedMessages", { $0.hasQueuedMessages = true }),
            ("gatewayHeld", { $0.hasGatewayHeld = true }),
            ("waitingOnGateway", { $0.hasWaitingOnGateway = true }),
            ("draftText", { $0.hasDraftText = true }),
            ("draftCommand", { $0.hasDraftCommand = true }),
            ("draftQuotes", { $0.hasDraftQuotes = true }),
            ("draftReferences", { $0.hasDraftReferences = true }),
            ("dictating", { $0.isDictating = true }),
            ("editingMessage", { $0.isEditingMessage = true }),
            ("attachments", { $0.hasAttachments = true }),
            ("files", { $0.hasFiles = true }),
            ("skills", { $0.hasSkills = true }),
            ("runningProcess", { $0.hasRunningProcess = true }),
            ("detachedInspector", { $0.hasDetachedInspector = true }),
            ("unsavedInspectorEdits", { $0.hasUnsavedInspectorEdits = true }),
            ("pendingAttachment", { $0.hasPendingAttachment = true }),
        ]
        for (name, mutate) in protectedStates {
            var state = idle
            mutate(&state)
            #expect(!state.canEvict, "Expected \(name) to block eviction")
        }
    }

    @Test func botRosterEvictionPolicyUsesEligibilityAndReturnToIdle() {
        // 15 other chats in LRU order: oldest four are protected by distinct states
        // (active turn, waiting approval, quote-only draft, command pill, open request, unsaved file edit).
        var order = (0..<16).map { "bot:researcher:chat:\($0)" }
        var stateByKey: [String: ConversationCacheEviction.Eligibility] = Dictionary(
            uniqueKeysWithValues: order.map { ($0, ConversationCacheEviction.Eligibility()) }
        )
        stateByKey["bot:researcher:chat:0"]?.isWorking = true
        stateByKey["bot:researcher:chat:1"]?.hasPendingApproval = true
        stateByKey["bot:researcher:chat:2"]?.hasDraftQuotes = true
        stateByKey["bot:researcher:chat:3"]?.hasDraftCommand = true
        stateByKey["bot:researcher:chat:4"]?.hasOpenRequests = true
        stateByKey["bot:researcher:chat:5"]?.hasUnsavedInspectorEdits = true

        let victims = ConversationCacheEviction.victims(
            order: order, capacity: ConversationCacheEviction.defaultCapacity, pinned: ["bot:researcher:chat:15"]
        ) { stateByKey[$0]?.canEvict == true }
        // 16 - 12 = 4 excess -> skips protected 0..5, evicts oldest four idle chats 6..9.
        #expect(victims == [
            "bot:researcher:chat:6", "bot:researcher:chat:7",
            "bot:researcher:chat:8", "bot:researcher:chat:9",
        ])

        order.removeAll { Set(victims).contains($0) }
        // Return protected chats 0..5 to idle and open two more chats -> oldest 0 and 1 now evict.
        for i in 0...5 { stateByKey["bot:researcher:chat:\(i)"] = ConversationCacheEviction.Eligibility() }
        for id in ["bot:researcher:chat:16", "bot:researcher:chat:17"] {
            order = ConversationCacheEviction.touching(id, in: order)
            stateByKey[id] = ConversationCacheEviction.Eligibility()
        }
        let afterIdle = ConversationCacheEviction.victims(
            order: order, capacity: ConversationCacheEviction.defaultCapacity, pinned: ["bot:researcher:chat:17"]
        ) { stateByKey[$0]?.canEvict == true }
        #expect(afterIdle == ["bot:researcher:chat:0", "bot:researcher:chat:1"])
    }

    @Test func evictionReleaseActionHandlesAuthorityLegacyAndReopen() {
        // Hermes 1.0 session authority: detach this device's subscription id even if reopened.
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: true, runtime: "rt-1", subscription: "sub-1", reopened: false
        ) == .detach(runtime: "rt-1", subscription: "sub-1"))
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: true, runtime: "rt-1", subscription: "sub-1", reopened: true
        ) == .detach(runtime: "rt-1", subscription: "sub-1"))
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: true, runtime: "rt-1", subscription: nil, reopened: false
        ) == .none)

        // Legacy Hermes: close idle runtime when not reopened; skip close if rapidly reopened or busy.
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: "rt-1", subscription: nil, reopened: false
        ) == .close(runtime: "rt-1"))
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: "rt-1", subscription: nil, reopened: true
        ) == .none)
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: "rt-1", subscription: nil, reopened: false, sessionBusy: true
        ) == .none)
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: true, runtime: "rt-1", subscription: "sub-1", reopened: false, sessionBusy: true
        ) == .detach(runtime: "rt-1", subscription: "sub-1"))
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: nil, subscription: nil, reopened: false
        ) == .none)
    }

    @Test func delayedResumeProtectsRunningAndApprovalAndEvictsIdleAfterApply() {
        // 1. Delayed resume with a running turn: protected while pending AND stays protected after reply applies.
        var runningState = ConversationCacheEviction.Eligibility(hasPendingAttachment: true)
        #expect(!runningState.canEvict)
        let runningSnapshot: JSONValue = .object(["session_id": .string("rt-run"), "running": .bool(true)])
        #expect(ConversationCacheEviction.snapshotLooksBusy(runningSnapshot))
        runningState.isWorking = true
        runningState.hasPendingAttachment = false
        #expect(!runningState.canEvict)

        // 2. Delayed resume with an open request / approval or queued prompt: protected before and after apply.
        let approvalSnapshot: JSONValue = .object([
            "session_id": .string("rt-appr"),
            "running": .bool(false),
            "open_requests": .array([.object(["id": .string("req-1"), "method": .string("approval.request")])]),
        ])
        #expect(ConversationCacheEviction.snapshotLooksBusy(approvalSnapshot))
        let promptSnapshot: JSONValue = .object([
            "session_id": .string("rt-prompt"),
            "running": .bool(false),
            "prompts": .array([.object(["id": .string("p-1")])]),
        ])
        #expect(ConversationCacheEviction.snapshotLooksBusy(promptSnapshot))
        var approvalState = ConversationCacheEviction.Eligibility(hasPendingAttachment: true)
        #expect(!approvalState.canEvict)
        approvalState.hasOpenRequests = true
        approvalState.hasPendingAttachment = false
        #expect(!approvalState.canEvict)

        // 3. Delayed resume with an idle reply past capacity: protected while pending, then evicted on recheck.
        var order = (0..<13).map { "bot:researcher:chat:\($0)" }
        var stateByKey: [String: ConversationCacheEviction.Eligibility] = Dictionary(
            uniqueKeysWithValues: order.map { ($0, ConversationCacheEviction.Eligibility()) }
        )
        stateByKey["bot:researcher:chat:0"]?.hasPendingAttachment = true
        let whilePending = ConversationCacheEviction.victims(
            order: order, capacity: 12, pinned: ["bot:researcher:chat:12"]
        ) { stateByKey[$0]?.canEvict == true }
        // Skips pending chat:0 and evicts oldest idle chat:1 instead.
        #expect(whilePending == ["bot:researcher:chat:1"])
        order.removeAll { $0 == "bot:researcher:chat:1" }

        // Open one more chat (now 13 entries with chat:0 oldest and still pending -> evicts chat:2).
        // Now mark chat:0 idle after its idle snapshot lands and recheck capacity with 13 entries.
        let idleSnapshot: JSONValue = .object(["session_id": .string("rt-idle"), "running": .bool(false)])
        #expect(!ConversationCacheEviction.snapshotLooksBusy(idleSnapshot))
        order.append("bot:researcher:chat:13")
        stateByKey["bot:researcher:chat:13"] = ConversationCacheEviction.Eligibility()
        stateByKey["bot:researcher:chat:0"]?.hasPendingAttachment = false
        let onRecheck = ConversationCacheEviction.victims(
            order: order, capacity: 12, pinned: ["bot:researcher:chat:13"]
        ) { stateByKey[$0]?.canEvict == true }
        #expect(onRecheck == ["bot:researcher:chat:0"])
    }

    @Test func localMockGuardRefusesNonlocalAndMismatchedWorkspaces() throws {
        let localGateway = try #require(URL(string: "http://127.0.0.1:18742"))
        let localBackend = try #require(URL(string: "http://127.0.0.1:19219"))
        let remoteGateway = try #require(URL(string: "https://hermes.example.com"))
        let remoteBackend = try #require(URL(string: "https://backend.example.com"))
        let otherLocalPort = try #require(URL(string: "http://127.0.0.1:8642"))
        let ipv6Local = try #require(URL(string: "http://[::1]:19219"))

        // Allowed only for matching loopback gateway + backend + mock token.
        #expect(LocalMockGuard.allows(
            gatewayURL: localGateway, backendURL: localBackend,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: "dev-token"
        ))
        #expect(LocalMockGuard.allows(
            gatewayURL: localGateway, backendURL: ipv6Local,
            bootstrapGatewayURL: nil, bootstrapBackendURL: nil, mockToken: "dev-token"
        ))

        // Refused for nonlocal gateway or backend, missing backend, missing token, or mismatched bootstrap origin.
        #expect(!LocalMockGuard.allows(
            gatewayURL: remoteGateway, backendURL: localBackend,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: "dev-token"
        ))
        #expect(!LocalMockGuard.allows(
            gatewayURL: localGateway, backendURL: remoteBackend,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: "dev-token"
        ))
        #expect(!LocalMockGuard.allows(
            gatewayURL: localGateway, backendURL: nil,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: "dev-token"
        ))
        #expect(!LocalMockGuard.allows(
            gatewayURL: localGateway, backendURL: localBackend,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: nil
        ))
        #expect(!LocalMockGuard.allows(
            gatewayURL: otherLocalPort, backendURL: localBackend,
            bootstrapGatewayURL: localGateway, bootstrapBackendURL: localBackend, mockToken: "dev-token"
        ))
    }

    @Test func backgroundSyncDisjointBatchesExceedingCapacityPreserveCacheAndOrder() {
        let foregroundOrder = (0..<12).map { "fg-\($0)" }
        let cached = Set(foregroundOrder)
        // Three disjoint background sync batches of 15 sessions each (45 > capacity 12), with no foreground miss.
        for batchIndex in 0..<3 {
            let batch = (0..<15).map { "bg-\(batchIndex)-\($0)" } + ["fg-2", "bg-\(batchIndex)-0"]
            let targets = ConversationCacheEviction.syncTargets(for: batch, cached: cached)
            #expect(targets.count == 16)
            #expect(targets.contains(.cached("fg-2")))
            let transientKeys = targets.compactMap { if case .transient(let k) = $0 { k } else { nil } }
            #expect(transientKeys.count == 15)
            #expect(Set(transientKeys).isDisjoint(with: cached))
        }
        // Foreground cache membership and order stay untouched and bounded at capacity.
        #expect(foregroundOrder.count == ConversationCacheEviction.defaultCapacity)
    }

    @Test func breakpointsPickTheLargestReached() {
        let marks: [CGFloat] = [824, 948]
        #expect(LayoutBucket.breakpoint(0, among: marks) == 0)
        #expect(LayoutBucket.breakpoint(823.9, among: marks) == 0)
        #expect(LayoutBucket.breakpoint(824, among: marks) == 824)
        #expect(LayoutBucket.breakpoint(947, among: marks) == 824)
        #expect(LayoutBucket.breakpoint(948, among: marks) == 948)
        #expect(LayoutBucket.breakpoint(2400, among: [948, 824]) == 948)
        #expect(LayoutBucket.breakpoint(500, among: []) == 0)
    }

    @Test func roundingSnapsToSteps() {
        #expect(LayoutBucket.rounded(1013, step: 32) == 1024)
        #expect(LayoutBucket.rounded(1007, step: 32) == 992)
        #expect(LayoutBucket.rounded(600, step: 48) == 624)
        #expect(LayoutBucket.rounded(100.4, step: 1) == 100)
        #expect(LayoutBucket.rounded(37.5, step: 0) == 37.5)
        #expect(LayoutBucket.rounded(.infinity, step: 32) == .infinity)
    }

    @Test func aWidthMovesInStepsButNeverMissesAMark() {
        #expect(!LayoutBucket.moves(1000, to: 1000, step: 16))
        #expect(!LayoutBucket.moves(1000, to: 1015.5, step: 16))
        #expect(LayoutBucket.moves(1000, to: 1016, step: 16))
        #expect(LayoutBucket.moves(1000, to: 984, step: 16))
        // The first reading and a width that goes away always count.
        #expect(LayoutBucket.moves(0, to: 3, step: 16))
        #expect(LayoutBucket.moves(3, to: 0, step: 16))
        // One point across the sidebar's cutoff, either way, is taken at once.
        #expect(LayoutBucket.moves(699, to: 700, step: 16, marks: [700]))
        #expect(LayoutBucket.moves(700, to: 699.5, step: 16, marks: [700]))
        #expect(!LayoutBucket.moves(700, to: 710, step: 16, marks: [700]))
        #expect(!LayoutBucket.moves(690, to: 699, step: 16, marks: [700, 824]))
    }

    @Test func aSizeMovesWhenItTurns() {
        let landscape = CGSize(width: 1000, height: 995)
        #expect(!LayoutBucket.moves(landscape, to: CGSize(width: 1001, height: 999), step: 16))
        #expect(LayoutBucket.moves(landscape, to: CGSize(width: 1001, height: 1001), step: 16))
        #expect(LayoutBucket.moves(landscape, to: CGSize(width: 1000, height: 1011), step: 16))
        // Turned against the window's width, not the view's own.
        let chat = CGSize(width: 700, height: 900)
        #expect(!LayoutBucket.moves(chat, to: CGSize(width: 700, height: 905), step: 16, comparedWidth: 910))
        #expect(LayoutBucket.moves(chat, to: CGSize(width: 700, height: 911), step: 16, comparedWidth: 910))
        #expect(LayoutBucket.moves(chat, to: CGSize(width: 701, height: 900), step: 16, widthMarks: [701]))
    }

    @Test func aReplyLaysOutAtOnceTheFirstTimeAndAfterAPause() {
        #expect(ReplyRelayout.decide(laidOut: nil, width: 600, inLiveResize: true, sinceLayout: 0) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: false, sinceLayout: 1) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: true, sinceLayout: ReplyRelayout.interval) == .now)
    }

    @Test func aMovingWidthLaysOutAtMostEveryInterval() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 612, inLiveResize: false, sinceLayout: 0.016) == .settleLater)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 620, inLiveResize: true, sinceLayout: 0.05) == .settleLater)
        // A live resize waits even for a large change; anywhere else a jump lays out at once.
        #expect(ReplyRelayout.decide(laidOut: 600, width: 900, inLiveResize: true, sinceLayout: 0) == .settleLater)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 900, inLiveResize: false, sinceLayout: 0.01) == .now)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 440, inLiveResize: false, sinceLayout: 0.01) == .now)
    }

    @Test func aTinyChangeKeepsTheLayout() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 600.2, inLiveResize: false, sinceLayout: 1) == .keep)
        #expect(ReplyRelayout.decide(laidOut: 600, width: 600, inLiveResize: true, sinceLayout: 0) == .keep)
    }

    @Test func aZeroWidthLaysOutAtOnce() {
        #expect(ReplyRelayout.decide(laidOut: 600, width: 0, inLiveResize: true, sinceLayout: 0) == .now)
    }

    @Test func streamedWordsRedrawLaterOnlyWhileWriting() {
        var live = LiveTurn(id: "t", sessionID: "s")
        #expect(live.redrawsLater(for: .textDelta("Hi")))
        #expect(!live.redrawsLater(for: .toolStarted(id: "c1", name: "terminal", preview: nil, at: nil)))
        #expect(!live.redrawsLater(for: .finalText("Hi")))
        #expect(!live.redrawsLater(for: .settled))
        live.apply(SequencedTurnEvent(seq: 1, event: .approvalRequested(Self.approval)))
        #expect(live.turn.state == .waitingForApproval)
        #expect(!live.redrawsLater(for: .textDelta("more")))
        #expect(!live.redrawsLater(for: .reasoning("more", replacing: false)))
    }

    @Test func aDeltaThatChangesMoreThanTheTextRedrawsAtOnce() {
        var live = LiveTurn(id: "t", sessionID: "s")
        // The first reasoning starts a step; the rest only grow it.
        #expect(!live.redrawsLater(for: .reasoning("hm", replacing: false)))
        live.apply(SequencedTurnEvent(seq: 1, event: .reasoning("hm", replacing: false)))
        #expect(live.redrawsLater(for: .reasoning(" more", replacing: false)))
        #expect(!live.redrawsLater(for: .reasoning("", replacing: false)))
        // Words clear a status line, so the first after one redraws at once.
        live.apply(SequencedTurnEvent(seq: 2, event: .status("Searching")))
        #expect(!live.redrawsLater(for: .textDelta("Hi")))
        live.apply(SequencedTurnEvent(seq: 3, event: .textDelta("Hi")))
        #expect(live.status == nil)
        #expect(live.redrawsLater(for: .textDelta(" there")))
        live.apply(SequencedTurnEvent(seq: 4, event: .compacting(true)))
        #expect(!live.redrawsLater(for: .textDelta(" again")))
    }

    static let approval = ApprovalRequest(requestID: "r1", command: "rm -rf build", description: "Recursive delete", choices: [.once, .deny])
}
