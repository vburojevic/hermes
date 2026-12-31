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
            ("visibleHelpers", { $0.hasVisibleHelpers = true }),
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

        // Legacy Hermes: close idle runtime when not reopened; skip close if rapidly reopened.
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: "rt-1", subscription: nil, reopened: false
        ) == .close(runtime: "rt-1"))
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: "rt-1", subscription: nil, reopened: true
        ) == .none)
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: nil, subscription: nil, reopened: false
        ) == .none)
    }

    @MainActor
    private final class DelayedResumeGate {
        private var startWaiter: CheckedContinuation<Void, Never>?
        private var resumeWaiter: CheckedContinuation<JSONValue?, Never>?
        private(set) var startCount = 0

        func waitForReply() async -> JSONValue? {
            startCount += 1
            startWaiter?.resume()
            startWaiter = nil
            return await withCheckedContinuation { continuation in
                resumeWaiter = continuation
            }
        }

        func waitUntilStarted() async {
            if startCount > 0 { return }
            await withCheckedContinuation { continuation in
                startWaiter = continuation
            }
        }

        func deliver(_ snapshot: JSONValue?) {
            let continuation = resumeWaiter
            resumeWaiter = nil
            continuation?.resume(returning: snapshot)
        }
    }

    @MainActor
    private final class MockAttachedChat {
        let key: String
        let attachment = ConversationCacheEviction.PendingAttachment()
        var sessionPrompts = SessionPrompts()
        var isEvicted = false
        var runtimeSessionID: String?
        var subscriptionID: String?
        var isWorking = false
        var hasLiveTurn = false
        var hasPendingApproval = false
        var hasOpenRequests = false
        var hasGatewayHeld = false

        init(key: String) { self.key = key }

        var eligibility: ConversationCacheEviction.Eligibility {
            ConversationCacheEviction.Eligibility(
                isWorking: isWorking,
                hasLiveTurn: hasLiveTurn,
                hasPendingApproval: hasPendingApproval,
                hasOpenRequests: hasOpenRequests,
                hasGatewayHeld: hasGatewayHeld,
                hasPendingAttachment: attachment.isPending
            )
        }

        func apply(_ snapshot: ConversationCacheEviction.ResumeSnapshot) -> Bool {
            runtimeSessionID = snapshot.runtimeSessionID
            subscriptionID = snapshot.subscriptionID
            if snapshot.isRunning {
                isWorking = true
                hasLiveTurn = true
            }
            if snapshot.queuedPrompt != nil {
                hasGatewayHeld = true
            }
            if snapshot.pendingConnection != nil {
                hasOpenRequests = true
            }
            if let rawPrompts = snapshot.rawPrompts {
                let listed = sessionPrompts.list(rawPrompts)
                for card in listed.cards {
                    switch card {
                    case .approval: hasPendingApproval = true
                    case .question: hasOpenRequests = true
                    }
                }
            }
            for request in snapshot.openRequests {
                switch request {
                case .approval: hasPendingApproval = true
                case .request: hasOpenRequests = true
                }
            }
            return snapshot.isRunning
        }
    }

    @MainActor
    @Test func delayedResumeProtectsRunningAndApprovalAndEvictsIdleAfterApply() async {
        // Exercises the production PendingAttachment + ResumeSnapshot transition:
        // 1. While session.resume is in flight, hasPendingAttachment blocks eviction.
        // 2. When the reply lands, apply runs BEFORE hasPendingAttachment clears.
        // 3. After apply clears hasPendingAttachment and triggers onSettled, busy chats stay
        //    protected by their applied state while an idle chat past capacity evicts promptly.
        func runDelayedAttach(
            snapshot: JSONValue,
            expectRunning: Bool,
            expectEvictedAfterSettle: Bool
        ) async -> (chat: MockAttachedChat, evicted: [String], pendingDuringApply: Bool, canEvictDuringApply: Bool, pendingDuringSettle: Bool) {
            var order = (0..<13).map { "bot:researcher:chat:\($0)" }
            var chats: [String: MockAttachedChat] = Dictionary(
                uniqueKeysWithValues: order.map { ($0, MockAttachedChat(key: $0)) }
            )
            let targetKey = "bot:researcher:chat:0"
            let target = chats[targetKey]!
            var pinned: Set<String> = ["bot:researcher:chat:12"]
            var evicted: [String] = []

            func recheckCapacity() {
                let victims = ConversationCacheEviction.victims(
                    order: order, capacity: ConversationCacheEviction.defaultCapacity, pinned: pinned
                ) { chats[$0]?.eligibility.canEvict == true }
                for victim in victims {
                    chats[victim]?.isEvicted = true
                    chats.removeValue(forKey: victim)
                    evicted.append(victim)
                }
                order.removeAll { Set(victims).contains($0) }
            }

            let gate = DelayedResumeGate()
            var pendingDuringApply = false
            var canEvictDuringApply = true
            var pendingDuringSettle = true

            let attachTask = Task<Bool?, Never> { @MainActor in
                await target.attachment.attach(
                    shouldContinue: { !target.isEvicted },
                    resume: { await gate.waitForReply() },
                    apply: { decoded in
                        // Production invariant: snapshot applies while hasPendingAttachment is still true.
                        pendingDuringApply = target.attachment.isPending
                        canEvictDuringApply = target.eligibility.canEvict
                        return target.apply(decoded)
                    },
                    onSettled: {
                        pendingDuringSettle = target.attachment.isPending
                        recheckCapacity()
                    }
                )
            }

            await gate.waitUntilStarted()
            #expect(target.attachment.isPending)
            #expect(!target.eligibility.canEvict)

            // Past capacity while resume is in flight: skips pending chat:0 and evicts oldest idle chat:1.
            recheckCapacity()
            #expect(evicted == ["bot:researcher:chat:1"])
            #expect(chats[targetKey] != nil)

            // Open another chat so cache is back at 13 with chat:0 still oldest.
            let extraKey = "bot:researcher:chat:13"
            order = ConversationCacheEviction.touching(extraKey, in: order)
            chats[extraKey] = MockAttachedChat(key: extraKey)
            pinned = [extraKey]

            gate.deliver(snapshot)
            let result = await attachTask.value
            #expect(result == expectRunning)
            #expect(pendingDuringApply)
            #expect(!canEvictDuringApply)
            #expect(!pendingDuringSettle)
            #expect(!target.attachment.isPending)
            #expect((chats[targetKey] == nil) == expectEvictedAfterSettle)
            return (target, evicted, pendingDuringApply, canEvictDuringApply, pendingDuringSettle)
        }

        // 1. Running turn: protected while pending, during apply, and after settle.
        let runningSnapshot: JSONValue = .object([
            "session_id": .string("rt-run"),
            "running": .bool(true),
        ])
        let runningOutcome = await runDelayedAttach(
            snapshot: runningSnapshot, expectRunning: true, expectEvictedAfterSettle: false
        )
        #expect(runningOutcome.chat.isWorking)
        #expect(!runningOutcome.chat.eligibility.canEvict)
        #expect(runningOutcome.evicted == ["bot:researcher:chat:1", "bot:researcher:chat:2"])

        // 2. Legacy open_requests approval: protected before, during, and after apply.
        let approvalSnapshot: JSONValue = .object([
            "session_id": .string("rt-appr"),
            "running": .bool(false),
            "open_requests": .array([
                .object([
                    "id": .string("srq-1"),
                    "method": .string("approval"),
                    "params": .object([
                        "request_id": .string("req-1"),
                        "command": .string("rm -rf build"),
                        "description": .string("Recursive delete"),
                        "choices": .array([.string("once"), .string("deny")]),
                    ]),
                ]),
            ]),
        ])
        let approvalOutcome = await runDelayedAttach(
            snapshot: approvalSnapshot, expectRunning: false, expectEvictedAfterSettle: false
        )
        #expect(approvalOutcome.chat.hasPendingApproval)
        #expect(!approvalOutcome.chat.eligibility.canEvict)

        // 3. Hermes 0.23 session prompt (prompts): protected before, during, and after apply.
        let promptSnapshot: JSONValue = .object([
            "session_id": .string("rt-prompt"),
            "running": .bool(false),
            "prompts": .array([
                .object([
                    "prompt_id": .string("p-1"),
                    "kind": .string("clarify"),
                    "execution_generation": .number(1),
                    "question": .string("Which target should I build?"),
                    "choices": .array([.string("iOS"), .string("macOS")]),
                ]),
            ]),
        ])
        let promptOutcome = await runDelayedAttach(
            snapshot: promptSnapshot, expectRunning: false, expectEvictedAfterSettle: false
        )
        #expect(promptOutcome.chat.hasOpenRequests)
        #expect(!promptOutcome.chat.eligibility.canEvict)

        // 4. Queued prompt and pending connection: both protect the chat after apply.
        let queuedSnapshot: JSONValue = .object([
            "session_id": .string("rt-queued"),
            "running": .bool(false),
            "queued": .object(["user": .string("Follow up next")]),
        ])
        let queuedOutcome = await runDelayedAttach(
            snapshot: queuedSnapshot, expectRunning: false, expectEvictedAfterSettle: false
        )
        #expect(queuedOutcome.chat.hasGatewayHeld)
        #expect(!queuedOutcome.chat.eligibility.canEvict)

        let connectionSnapshot: JSONValue = .object([
            "session_id": .string("rt-conn"),
            "running": .bool(false),
            "pending_connection": .object([
                "op_id": .string("op-1"),
                "targets": .array([.object(["name": .string("github"), "kind": .string("connector")])]),
            ]),
        ])
        let connectionOutcome = await runDelayedAttach(
            snapshot: connectionSnapshot, expectRunning: false, expectEvictedAfterSettle: false
        )
        #expect(connectionOutcome.chat.hasOpenRequests)
        #expect(!connectionOutcome.chat.eligibility.canEvict)

        // 5. Idle reply past capacity: protected while pending, then evicted on onSettled recheck.
        let idleSnapshot: JSONValue = .object([
            "session_id": .string("rt-idle"),
            "running": .bool(false),
        ])
        let idleOutcome = await runDelayedAttach(
            snapshot: idleSnapshot, expectRunning: false, expectEvictedAfterSettle: true
        )
        #expect(idleOutcome.evicted == ["bot:researcher:chat:1", "bot:researcher:chat:0"])
        #expect(ConversationCacheEviction.releaseAction(
            sessionAuthority: false, runtime: idleOutcome.chat.runtimeSessionID, subscription: nil, reopened: false
        ) == .close(runtime: "rt-idle"))
    }

    @MainActor
    @Test func pendingAttachmentCoalescesFailsCleanlyAndRespectsCancellation() async {
        // Coalescing + waitIfPending: two attaches and a waiter share one resume RPC and observe applied state.
        let chat = MockAttachedChat(key: "bot:researcher:chat:0")
        let gate = DelayedResumeGate()
        var settledCount = 0

        let first = Task<Bool?, Never> { @MainActor in
            await chat.attachment.attach(
                shouldContinue: { !chat.isEvicted },
                resume: { await gate.waitForReply() },
                apply: { chat.apply($0) },
                onSettled: { settledCount += 1 }
            )
        }
        await gate.waitUntilStarted()
        let second = Task<Bool?, Never> { @MainActor in
            await chat.attachment.attach(
                shouldContinue: { !chat.isEvicted },
                resume: {
                    Issue.record("Expected coalesced attach not to start a second resume")
                    return nil
                },
                apply: { chat.apply($0) },
                onSettled: { settledCount += 1 }
            )
        }
        let waiter = Task<Bool, Never> { @MainActor in
            await chat.attachment.waitIfPending()
            return chat.isWorking
        }
        await Task.yield()
        #expect(gate.startCount == 1)

        gate.deliver(.object(["session_id": .string("rt-coalesced"), "running": .bool(true)]))
        #expect(await first.value == true)
        #expect(await second.value == true)
        #expect(await waiter.value == true)
        #expect(settledCount == 1)
        #expect(!chat.attachment.isPending)

        // Failed resume (nil): skips apply, clears isPending, and still runs onSettled so idle chats can evict.
        let failedChat = MockAttachedChat(key: "bot:researcher:chat:failed")
        var failedApplied = false
        var failedSettled = false
        let failedResult = await failedChat.attachment.attach(
            shouldContinue: { !failedChat.isEvicted },
            resume: { nil },
            apply: { _ in failedApplied = true; return false },
            onSettled: { failedSettled = true }
        )
        #expect(failedResult == nil)
        #expect(!failedApplied)
        #expect(failedSettled)
        #expect(!failedChat.attachment.isPending)

        // Cancel + restart race: an older cancelled attach unwinding never clears the newer attach's isPending.
        let racedChat = MockAttachedChat(key: "bot:researcher:chat:race")
        let gate1 = DelayedResumeGate()
        let gate2 = DelayedResumeGate()
        var racedSettled = 0
        let firstAttempt = Task<Bool?, Never> { @MainActor in
            await racedChat.attachment.attach(
                shouldContinue: { !racedChat.isEvicted },
                resume: { await gate1.waitForReply() },
                apply: { racedChat.apply($0) },
                onSettled: { racedSettled += 1 }
            )
        }
        await gate1.waitUntilStarted()
        racedChat.attachment.cancel()
        #expect(!racedChat.attachment.isPending)

        let secondAttempt = Task<Bool?, Never> { @MainActor in
            await racedChat.attachment.attach(
                shouldContinue: { !racedChat.isEvicted },
                resume: { await gate2.waitForReply() },
                apply: { racedChat.apply($0) },
                onSettled: { racedSettled += 1 }
            )
        }
        await gate2.waitUntilStarted()
        #expect(racedChat.attachment.isPending)

        // Unwind the cancelled first attempt while the second is still in flight.
        gate1.deliver(.object(["session_id": .string("rt-stale"), "running": .bool(false)]))
        #expect(await firstAttempt.value == nil)
        #expect(racedChat.attachment.isPending)
        #expect(racedSettled == 0)
        #expect(racedChat.runtimeSessionID == nil)

        gate2.deliver(.object(["session_id": .string("rt-fresh"), "running": .bool(false)]))
        #expect(await secondAttempt.value == false)
        #expect(!racedChat.attachment.isPending)
        #expect(racedSettled == 1)
        #expect(racedChat.runtimeSessionID == "rt-fresh")

        // Reverse completion order: cancel A while suspended, start B, deliver and await B, then deliver A
        // while the model remains alive and unevicted. Only B settles and B's runtime survives.
        let reverseRaceChat = MockAttachedChat(key: "bot:researcher:chat:race-reverse")
        let reverseGateA = DelayedResumeGate()
        let reverseGateB = DelayedResumeGate()
        var reverseSettledFrom: [String] = []
        let attemptA = Task<Bool?, Never> { @MainActor in
            await reverseRaceChat.attachment.attach(
                shouldContinue: { !reverseRaceChat.isEvicted },
                resume: { await reverseGateA.waitForReply() },
                apply: { reverseRaceChat.apply($0) },
                onSettled: { reverseSettledFrom.append("A") }
            )
        }
        await reverseGateA.waitUntilStarted()
        reverseRaceChat.attachment.cancel()
        #expect(!reverseRaceChat.attachment.isPending)

        let attemptB = Task<Bool?, Never> { @MainActor in
            await reverseRaceChat.attachment.attach(
                shouldContinue: { !reverseRaceChat.isEvicted },
                resume: { await reverseGateB.waitForReply() },
                apply: { reverseRaceChat.apply($0) },
                onSettled: { reverseSettledFrom.append("B") }
            )
        }
        await reverseGateB.waitUntilStarted()
        #expect(reverseRaceChat.attachment.isPending)

        // Complete B first so inFlight clears before A unwinds.
        reverseGateB.deliver(.object(["session_id": .string("rt-b"), "running": .bool(false)]))
        #expect(await attemptB.value == false)
        #expect(!reverseRaceChat.attachment.isPending)
        #expect(reverseSettledFrom == ["B"])
        #expect(reverseRaceChat.runtimeSessionID == "rt-b")

        // Now unwind stale A while the model is still alive and unevicted: A must not settle or overwrite B.
        reverseGateA.deliver(.object(["session_id": .string("rt-a-stale"), "running": .bool(true)]))
        #expect(await attemptA.value == nil)
        #expect(!reverseRaceChat.attachment.isPending)
        #expect(reverseSettledFrom == ["B"])
        #expect(reverseRaceChat.runtimeSessionID == "rt-b")
        #expect(!reverseRaceChat.isWorking && !reverseRaceChat.hasLiveTurn)

        // Cancel without replacement on an unevicted model still runs onSettled once so capacity can recheck.
        let cancelOnlyChat = MockAttachedChat(key: "bot:researcher:chat:cancel-only")
        let cancelOnlyGate = DelayedResumeGate()
        var cancelOnlySettled = 0
        let cancelOnlyTask = Task<Bool?, Never> { @MainActor in
            await cancelOnlyChat.attachment.attach(
                shouldContinue: { !cancelOnlyChat.isEvicted },
                resume: { await cancelOnlyGate.waitForReply() },
                apply: { cancelOnlyChat.apply($0) },
                onSettled: { cancelOnlySettled += 1 }
            )
        }
        await cancelOnlyGate.waitUntilStarted()
        cancelOnlyChat.attachment.cancel()
        #expect(!cancelOnlyChat.attachment.isPending)
        cancelOnlyGate.deliver(.object(["session_id": .string("rt-cancelled"), "running": .bool(true)]))
        #expect(await cancelOnlyTask.value == nil)
        #expect(cancelOnlySettled == 1)
        #expect(cancelOnlyChat.runtimeSessionID == nil)
        #expect(!cancelOnlyChat.isWorking && !cancelOnlyChat.hasLiveTurn)

        // Evicted while in flight: skips apply and does not re-trigger onSettled.
        let evictedChat = MockAttachedChat(key: "bot:researcher:chat:evicted")
        let evictedGate = DelayedResumeGate()
        var evictedApplied = false
        var evictedSettled = false
        let evictedTask = Task<Bool?, Never> { @MainActor in
            await evictedChat.attachment.attach(
                shouldContinue: { !evictedChat.isEvicted },
                resume: { await evictedGate.waitForReply() },
                apply: { _ in evictedApplied = true; return false },
                onSettled: { evictedSettled = true }
            )
        }
        await evictedGate.waitUntilStarted()
        evictedChat.isEvicted = true
        evictedGate.deliver(.object(["session_id": .string("rt-late"), "running": .bool(true)]))
        #expect(await evictedTask.value == nil)
        #expect(!evictedApplied)
        #expect(!evictedSettled)
        #expect(!evictedChat.attachment.isPending)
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
