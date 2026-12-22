import CoreGraphics
import Darwin
import Foundation
@testable import HermesKit
@testable import HermesPush
import Synchronization
import Testing

@Suite("Idle CPU, coalescing & network backoff")
struct IdleHygieneTests {

    // MARK: - PushSyncCoalescer

    @Test func coalescerDebouncesAndFlushesImmediately() {
        var coalescer = PushSyncCoalescer(debounceInterval: 2.0)
        let t0 = Date(timeIntervalSince1970: 1_000)

        #expect(coalescer.markDirty(.catalog, now: t0) == true)
        #expect(coalescer.scheduledFor == t0.addingTimeInterval(2.0))
        // A second mutation within the window extends the deadline without arming a new batch.
        #expect(coalescer.markDirty(.widgetDirectory, now: t0.addingTimeInterval(1.0)) == false)
        #expect(coalescer.pending == [.catalog, .widgetDirectory])
        #expect(coalescer.takeDue(now: t0.addingTimeInterval(2.5)).isEmpty)
        // Once the extended window expires, both dirty flags drain together.
        let due = coalescer.takeDue(now: t0.addingTimeInterval(3.0))
        #expect(due == [.catalog, .widgetDirectory])
        #expect(coalescer.pending.isEmpty)
        #expect(coalescer.scheduledFor == nil)

        // Synchronous flush drains only sync surfaces (including .botNames/.unread) and keeps async .faces.
        #expect(coalescer.markDirty([.botChats, .botNames, .catalog, .unread, .faces], now: t0.addingTimeInterval(4.0)) == true)
        let flushedSync = coalescer.flushSync(.syncFlushMask)
        #expect(flushedSync == [.botChats, .botNames, .catalog, .unread])
        #expect(coalescer.pending == [.faces])
        #expect(coalescer.scheduledFor != nil)

        let remaining = coalescer.flushNow()
        #expect(remaining == [.faces])
        #expect(coalescer.pending.isEmpty)
        #expect(coalescer.scheduledFor == nil)
    }

    @Test func coalescerDigestMemoizationSkipsUnchangedSurfaces() {
        var coalescer = PushSyncCoalescer()
        #expect(coalescer.needsSync(digest: 42, for: "catalog"))
        coalescer.recordSynced(digest: 42, for: "catalog")
        #expect(!coalescer.needsSync(digest: 42, for: "catalog"))
        #expect(coalescer.needsSync(digest: 99, for: "catalog"))
        coalescer.invalidate(surface: "catalog")
        #expect(coalescer.needsSync(digest: 42, for: "catalog"))
    }

    // MARK: - PushPeriodicSchedule (Finding 1)

    @Test func periodicScheduleHandlesColdLaunchRetryDisconnectReconnectAndMacBadge() {
        let gwID = UUID()
        let t0 = Date(timeIntervalSince1970: 10_000)

        // 1. Cold launch with roster offline: no eligible work -> nil (neither 3600 s sleep nor 1 s spin).
        let offline = PushPeriodicSchedule.Gateway(
            id: gwID, isOnline: false, isOn: false, isRegistering: false, registeredAt: nil
        )
        #expect(PushPeriodicSchedule.nextDelay(gateways: [offline], platform: .iOS(hasDeviceToken: true), now: t0) == nil)
        #expect(PushPeriodicSchedule.nextDelay(gateways: [offline], platform: .macOS(openAskedAt: .distantPast), now: t0) == nil)

        // 2. Roster comes online, check in flight (isRegistering): skip until check finishes.
        let inFlight = PushPeriodicSchedule.Gateway(
            id: gwID, isOnline: true, isOn: false, isRegistering: true, registeredAt: nil
        )
        #expect(PushPeriodicSchedule.nextDelay(gateways: [inFlight], platform: .iOS(hasDeviceToken: true), now: t0) == nil)

        // 3. Check fails -> retryLater sets registeredAt = t0 - 3600 + 30 -> wakes in 30 s, not 3600 s.
        let retry30 = PushPeriodicSchedule.Gateway(
            id: gwID, isOnline: true, isOn: false, isRegistering: false,
            registeredAt: t0.addingTimeInterval(-3600 + 30)
        )
        #expect(PushPeriodicSchedule.nextDelay(gateways: [retry30], platform: .iOS(hasDeviceToken: true), now: t0) == 30)

        // 4. Check succeeds on iOS without device token yet: presence skipped, waits 3600 s (no 1 s spin).
        let registeredNoToken = PushPeriodicSchedule.Gateway(
            id: gwID, isOnline: true, isOn: true, isRegistering: false,
            registeredAt: t0, lastPresenceAt: nil
        )
        #expect(PushPeriodicSchedule.nextDelay(gateways: [registeredNoToken], platform: .iOS(hasDeviceToken: false), now: t0) == 3600)

        // 5. Token arrives: overdue presence schedules 1 s; after reporting presence, schedules 50 s.
        #expect(PushPeriodicSchedule.nextDelay(gateways: [registeredNoToken], platform: .iOS(hasDeviceToken: true), now: t0) == 1)
        var afterPresence = registeredNoToken
        afterPresence.lastPresenceAt = t0
        #expect(PushPeriodicSchedule.nextDelay(gateways: [afterPresence], platform: .iOS(hasDeviceToken: true), now: t0.addingTimeInterval(10)) == 40)

        // 6. Disconnect while still marked isOn with overdue presence: skips offline gateway -> nil (no 1 s spin).
        var disconnected = afterPresence
        disconnected.isOnline = false
        #expect(PushPeriodicSchedule.nextDelay(gateways: [disconnected], platform: .iOS(hasDeviceToken: true), now: t0.addingTimeInterval(200)) == nil)
        #expect(PushPeriodicSchedule.nextDelay(gateways: [disconnected], platform: .macOS(openAskedAt: t0), now: t0.addingTimeInterval(200)) == nil)

        // 7. Reconnect: wakes promptly for registration/presence.
        var reconnected = disconnected
        reconnected.isOnline = true
        reconnected.registeredAt = nil
        reconnected.lastPresenceAt = nil
        #expect(PushPeriodicSchedule.nextDelay(gateways: [reconnected], platform: .iOS(hasDeviceToken: true), now: t0.addingTimeInterval(210)) == 1)

        // 8. macOS preserves 30 s badge refresh when online and enabled.
        let macOnline = PushPeriodicSchedule.Gateway(
            id: gwID, isOnline: true, isOn: true, isRegistering: false, registeredAt: t0
        )
        #expect(PushPeriodicSchedule.nextDelay(gateways: [macOnline], platform: .macOS(openAskedAt: t0), now: t0) == 30)
        #expect(PushPeriodicSchedule.nextDelay(gateways: [macOnline], platform: .macOS(openAskedAt: t0), now: t0.addingTimeInterval(12)) == 18)
    }

    // MARK: - PushPresenceGate (Finding 2)

    @Test func presenceGateBlocksDelayedForegroundSendAcrossBackgroundAndRapidReturn() {
        var gate = PushPresenceGate()
        let firstActiveGen = gate.didBecomeActive()
        #expect(gate.canSendForeground(for: firstActiveGen))

        // Delayed check is suspended while the app backgrounds and sends away.
        _ = gate.didEnterBackground()
        #expect(!gate.canSendForeground(for: firstActiveGen))

        // Even after a rapid return to foreground, the older check's generation stays invalid.
        let secondActiveGen = gate.didBecomeActive()
        #expect(secondActiveGen != firstActiveGen)
        #expect(!gate.canSendForeground(for: firstActiveGen))
        #expect(gate.canSendForeground(for: secondActiveGen))
    }

    // MARK: - PushWatchInputs & Bot names / equal-count / catalog inputs (Findings 3 & 4)

    @Test func watchInputsDetectEqualCountReplacementsRenamesCatalogChangesAndRegistration() {
        let gwID = UUID()
        let t0 = Date(timeIntervalSince1970: 5_000)

        func makeInputs(
            installationID: String? = nil,
            botTitle: String = "Ada",
            canonicalSessionID: String? = "sess_a",
            chatActivity: Date? = t0,
            botChats: [String: String] = ["sess_a": "ada"],
            botOtherChats: [String: String] = ["other_1": "ada"],
            sessionUpdatedAt: Date? = t0,
            streaming: Bool = false
        ) -> PushWatchInputs {
            PushWatchInputs(
                selectedBotID: gwID,
                gatewayOrder: [gwID],
                gateways: [
                    gwID: PushWatchInputs.GatewaySnapshot(
                        id: gwID,
                        name: "Home",
                        isOnline: true,
                        isConnected: true,
                        hasBackend: true,
                        sessionChatStreaming: streaming,
                        installationID: installationID,
                        visibleBots: [
                            PushWatchInputs.BotEntry(
                                name: "ada",
                                title: botTitle,
                                canonicalSessionID: canonicalSessionID,
                                chatActivity: chatActivity,
                                isDefault: true,
                                widgetSignature: 1
                            )
                        ],
                        botNames: ["ada": botTitle],
                        botChats: botChats,
                        botOtherChats: botOtherChats,
                        faceSignatures: ["ada": 100],
                        recentSessions: [
                            PushWatchInputs.SessionEntry(stableID: "chat_1", title: "Hello", preview: "Hi", updatedAt: sessionUpdatedAt)
                        ],
                        visibleChat: nil
                    )
                ]
            )
        }

        let base = makeInputs()

        // 1. Equal-size botChats replacement (same count = 1, different session ID).
        let replacedChat = makeInputs(botChats: ["sess_b": "ada"])
        #expect(replacedChat.dirtyAreas(from: base).contains(.botChats))

        // 2. Equal-size botOtherChats replacement.
        let replacedOther = makeInputs(botOtherChats: ["other_2": "ada"])
        #expect(replacedOther.dirtyAreas(from: base).contains(.botChats))

        // 3. Bot rename triggers .botNames independently of image/face freshness, and flushes synchronously.
        let renamed = makeInputs(botTitle: "Ada Lovelace")
        let renameDirty = renamed.dirtyAreas(from: base)
        #expect(renameDirty.contains(.botNames))
        #expect(renameDirty.contains(.catalog))
        #expect(renameDirty.contains(.widgetDirectory))
        var coalescer = PushSyncCoalescer(debounceInterval: 2.0)
        coalescer.markDirty(renameDirty, now: t0)
        // Flush inside the 2 s debounce window (and regardless of 600 s face render window) drains .botNames.
        #expect(coalescer.flushSync(.syncFlushMask).contains(.botNames))

        // 4. Catalog-only changes: canonical session ID, chatActivity, session date, capabilities.
        #expect(makeInputs(canonicalSessionID: "sess_new").dirtyAreas(from: base).contains(.catalog))
        #expect(makeInputs(chatActivity: t0.addingTimeInterval(60)).dirtyAreas(from: base).contains(.catalog))
        #expect(makeInputs(sessionUpdatedAt: t0.addingTimeInterval(30)).dirtyAreas(from: base).contains(.catalog))
        #expect(makeInputs(streaming: true).dirtyAreas(from: base).contains(.catalog))

        // 5. Registration after initial catalog write updates installationID and changes catalogDigest.
        let registered = makeInputs(installationID: "inst_home")
        #expect(registered.dirtyAreas(from: base).contains(.catalog))
        #expect(registered.catalogDigest() != base.catalogDigest())
    }

    // MARK: - BadgeApplyTracker (Finding 5)

    @Test func badgeApplyTrackerClearsAfterExternalExtensionWriteAndRetriesAfterFailure() {
        var tracker = BadgeApplyTracker()

        // Initial apply of 0 succeeds and skips duplicate foreground 0.
        #expect(tracker.shouldApply(0))
        let g1 = tracker.beginApply()
        tracker.didApply(0, generation: g1)
        #expect(!tracker.shouldApply(0))

        // Extension sets badge to 1 while away; activation / external notice invalidates tracker.
        tracker.invalidate()
        #expect(tracker.shouldApply(0))

        // A failed setBadgeCount must not cache the count so the next call retries.
        _ = tracker.beginApply()
        tracker.didFail()
        #expect(tracker.shouldApply(0))

        // Invalidation while setBadgeCount is in flight prevents stale completion from caching.
        let g2 = tracker.beginApply()
        tracker.invalidate()
        tracker.didApply(0, generation: g2)
        #expect(tracker.shouldApply(0))

        let g3 = tracker.beginApply()
        tracker.didApply(0, generation: g3)
        #expect(!tracker.shouldApply(0))
    }

    // MARK: - UnreadSyncBuffer + storage I/O counts (Finding 6)

    private final class CountingUserDefaults: UserDefaults, @unchecked Sendable {
        private let lock = NSLock()
        private var backing: [String: Any] = [:]
        private var readCount = 0
        private var writeCount = 0

        override func data(forKey defaultName: String) -> Data? {
            lock.lock()
            defer { lock.unlock() }
            readCount += 1
            return backing[defaultName] as? Data
        }

        override func set(_ value: Any?, forKey defaultName: String) {
            lock.lock()
            defer { lock.unlock() }
            writeCount += 1
            backing[defaultName] = value
        }

        override func removeObject(forKey defaultName: String) {
            lock.lock()
            defer { lock.unlock() }
            writeCount += 1
            backing[defaultName] = nil
        }

        func resetCounts() {
            lock.lock()
            defer { lock.unlock() }
            readCount = 0
            writeCount = 0
        }

        var reads: Int {
            lock.lock()
            defer { lock.unlock() }
            return readCount
        }

        var writes: Int {
            lock.lock()
            defer { lock.unlock() }
            return writeCount
        }
    }

    @Test func unreadSyncBufferAvoidsStorageIOOnUnchangedSnapshotsAndReconcilesAfterExtensionWrite() {
        let store = CountingUserDefaults()
        let app = PushShared(defaults: store)
        let ext = PushShared(defaults: store)
        let gw = UUID()
        let now = Date(timeIntervalSince1970: 20_000)

        var buffer = UnreadSyncBuffer()
        let countable = CountableChats(ids: ["chat_1", "chat_2"])
        let snap1 = UnreadSyncBuffer.Snapshot(
            chats: [UnreadChat(key: "chat_1", ids: ["chat_1"], since: now)],
            awaiting: [],
            countable: countable
        )

        // First submission marks dirty and flushes once.
        let submitted1 = buffer.submit(snap1, gateway: gw)
        #expect(submitted1)
        #expect(buffer.hasPending)
        let flushed1 = buffer.flush(into: app)
        #expect(flushed1)
        #expect(app.unread(gateway: gw).map(\.key) == ["chat_1"])

        // Repeated identical submissions perform ZERO UserDefaults reads or writes.
        store.resetCounts()
        for _ in 0..<10 {
            let changed = buffer.submit(snap1, gateway: gw)
            #expect(!changed)
        }
        #expect(!buffer.hasPending)
        let flushedAgain = buffer.flush(into: app)
        #expect(!flushedAgain)
        #expect(store.reads == 0)
        #expect(store.writes == 0)

        // Extension notes a read for chat_1 in the shared store while app is away.
        ext.noteRead(ReadMarks(chats: ["chat_1": now.addingTimeInterval(5)], rooms: [:]), gateway: gw, at: now.addingTimeInterval(5))
        #expect(app.unread(gateway: gw).isEmpty)

        // External read invalidates buffer so reconciling with an updated snapshot writes cleanly.
        buffer.invalidate(gateway: gw)
        let snap2 = UnreadSyncBuffer.Snapshot(
            chats: [UnreadChat(key: "chat_2", ids: ["chat_2"], since: now.addingTimeInterval(10))],
            awaiting: [],
            countable: countable
        )
        let submitted2 = buffer.submit(snap2, gateway: gw)
        #expect(submitted2)
        let flushed2 = buffer.flush(into: app)
        #expect(flushed2)
        #expect(app.unread(gateway: gw).map(\.key) == ["chat_2"])
    }

    // MARK: - PushShared memoization & conditional writes

    @Test func pushSharedStaysCoherentAcrossProcessesAndAvoidsRedundantWrites() {
        let suite = "idle-hygiene-\(UUID().uuidString)"
        let app = PushShared(suiteName: suite)
        let ext = PushShared(suiteName: suite)
        let home = UUID()
        let vps = UUID()
        let now = Date.now

        app.remember(installationID: "inst_home", appID: home, name: "Home")
        app.remember(installationID: "inst_vps", appID: vps, name: "VPS")
        app.recordCountable(CountableChats(ids: ["a"]), gateway: home)
        app.recordCountable(CountableChats(ids: ["v"]), gateway: vps)
        app.recordUnread([UnreadChat(key: "a", ids: ["a"], since: now)], gateway: home)
        app.recordOpen(1, gateway: "inst_vps", at: now)

        #expect(app.badge(at: now) == 2)
        #expect(app.badge(besides: home, at: now) == 1)
        #expect(app.badge(besides: vps, at: now) == 1)

        // Extension writes to the same suite; app's cache notices the changed UserDefaults bytes.
        ext.recordOpen(3, gateway: "inst_vps", at: now.addingTimeInterval(5))
        #expect(app.badge(at: now.addingTimeInterval(6)) == 4)
        #expect(app.badge(besides: home, at: now.addingTimeInterval(6)) == 3)

        // keepUnread with all present gateways returns false and preserves unread lists.
        #expect(!app.keepUnread(gateways: [home, vps]))
        #expect(app.unread(gateway: home).count == 1)
        // Pruning a removed gateway returns true and removes its share.
        #expect(app.keepUnread(gateways: [home]))
        #expect(app.badge(at: now.addingTimeInterval(6)) == 1)

        // recordShown skips rewrite when unchanged and fresh, still refreshes once stale.
        #expect(app.recordShown([home: 0], at: now))
        #expect(!app.recordShown([home: 0], at: now.addingTimeInterval(10)))
        #expect(app.recordShown([home: 1], at: now.addingTimeInterval(15)))
        #expect(app.recordShown(nil, at: now.addingTimeInterval(20)))
        #expect(!app.recordShown(nil, at: now.addingTimeInterval(25)))
    }

    // MARK: - Off-MainActor FacePainter CGContext rendering

    @Test func facePainterRendersStillImagesAndPNGsOffMainActor() async {
        let pngMagic: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let rendered = await Task.detached(priority: .utility) { () -> (CGImage?, Data?, Data?) in
            let look = FaceLook(profile: "ada", shape: "cloud", color: "#5856D6", customized: true)
            let bg = CGColor(srgbRed: 0.9451, green: 0.9451, blue: 0.9451, alpha: 1)
            let image = FacePainter.renderStillImage(
                look, mood: .working, size: 48, scale: 3, time: 0.6,
                canvasSize: CGSize(width: 60, height: 60), background: bg
            )
            let avatarPNG = FacePainter.renderAvatarPNG(look, size: 36, scale: 3)
            let photoPNG = image.flatMap { FacePainter.renderPhotoAvatarPNG($0, size: 36, scale: 3) }
            return (image, avatarPNG, photoPNG)
        }.value

        #expect(rendered.0?.width == 180)
        #expect(rendered.0?.height == 180)
        let avatarBytes = rendered.1.map { Array($0.prefix(8)) }
        let photoBytes = rendered.2.map { Array($0.prefix(8)) }
        #expect(avatarBytes == pngMagic)
        #expect(photoBytes == pngMagic)
    }

    // MARK: - LiveActivity IdlePollBackoff (Findings 7 & 8)

    @Test func idlePollBackoffScalesPastRetainedIdleSessionRowsAndRearmsDuring60sSleep() {
        var backoff = IdlePollBackoff()
        var tracker = ActivityTracker()
        let t0 = Date(timeIntervalSince1970: 30_000)

        // Running turn holds 5 s cadence.
        let runningRow = ActiveSession(sessionKey: "s1", status: "working", preview: "Thinking")
        let changedRunning = tracker.update(status: runningRow.status, preview: runningRow.preview)
        let activeWhileRunning = IdlePollBackoff.isPollActive(
            sessions: [runningRow], hasLiveLines: tracker.line != nil, linesChanged: changedRunning, hasWorkingAttached: false
        )
        #expect(activeWhileRunning)
        backoff.record(active: activeWhileRunning)
        #expect(backoff.interval(inBack: false) == 5)

        // Turn completes, but session remains listed with status "idle" (as mock & real backend emit).
        let idleRow = ActiveSession(sessionKey: "s1", status: "idle", preview: "Done")
        let changedOnSettle = tracker.update(status: idleRow.status, preview: idleRow.preview)
        #expect(changedOnSettle)
        // The settle poll itself observes the line change -> stays responsive one beat.
        backoff.record(active: IdlePollBackoff.isPollActive(
            sessions: [idleRow], hasLiveLines: tracker.line != nil, linesChanged: changedOnSettle, hasWorkingAttached: false
        ))
        #expect(backoff.interval(inBack: false) == 5)

        // Subsequent polls with the retained idle row back off 15 s -> 30 s -> 60 s -> 60 s.
        for expected in [15.0, 30.0, 60.0, 60.0] {
            let changed = tracker.update(status: idleRow.status, preview: idleRow.preview)
            let isActive = IdlePollBackoff.isPollActive(
                sessions: [idleRow], hasLiveLines: tracker.line != nil, linesChanged: changed, hasWorkingAttached: false
            )
            #expect(!isActive)
            backoff.record(active: isActive)
            #expect(backoff.interval(inBack: false) == expected)
        }

        // Event arrives while sleeping for 60 s: rearm returns 0.5 s and shortens the next deadline.
        #expect(backoff.nextDeadline(after: t0, inBack: false) == t0.addingTimeInterval(60))
        #expect(backoff.rearmDelayForEvent(inBack: true) == nil)
        backoff.record(active: false)
        backoff.record(active: false)
        backoff.record(active: false)
        #expect(backoff.interval(inBack: false) == 60)

        let wakeDelay = backoff.rearmDelayForEvent(inBack: false)
        #expect(wakeDelay == 0.5)
        #expect(backoff.interval(inBack: false) == 5)
        #expect(backoff.nextDeadline(after: t0, inBack: false) == t0.addingTimeInterval(5))
    }

    // MARK: - GroupRooms single-pass unread + lastLine

    @Test func countUnreadWithLineExtractsUnreadMentionAndLastLineInSingleWalk() async throws {
        let events: [RoomEvent] = [
            RoomEvent(seq: 10, kind: "message.user", actorKind: "user", actorID: nil,
                      payload: .object(["text": .string("Status update?")]), createdAt: Date(timeIntervalSince1970: 100)),
            RoomEvent(seq: 11, kind: "message.member", actorKind: "member", actorID: "ada",
                      payload: .object(["member_id": .string("ada"), "text": .string("@you Build is green.")]),
                      createdAt: Date(timeIntervalSince1970: 110)),
            RoomEvent(seq: 12, kind: "message.member", actorKind: "member", actorID: "ops",
                      payload: .object(["member_id": .string("ops"), "text": .string("Deploying now.")]),
                      createdAt: Date(timeIntervalSince1970: 120)),
            RoomEvent(seq: 13, kind: "room.activity", actorKind: "gateway", actorID: nil,
                      payload: .object(["status": .string("settled")]), createdAt: Date(timeIntervalSince1970: 125)),
        ]
        var fetches = 0
        let result = try await RoomTranscript.countUnreadWithLine(after: 10, latest: 13) { since, _ in
            fetches += 1
            let page = events.filter { $0.seq > since }
            return RoomLogPage(events: page, cursor: page.last?.seq ?? since, hasMore: false)
        }
        #expect(fetches == 1)
        #expect(result.count == 2)
        #expect(result.mention?.memberID == "ada")
        #expect(result.mention?.seq == 11)
        #expect(result.lastLine?.seq == 12)
        #expect(result.lastLine?.memberID == "ops")
        #expect(result.lastLine?.text == "Deploying now.")
        #expect(result.scannedFrom == 0)
        #expect(result.readTo == 13)
    }

    // MARK: - Pooled /health URLSession reuse + GatewaySocket background heartbeat

    @Test func healthSessionIsPooledDistinctAndEnforcesSameOriginRedirects() {
        #expect(HermesClient.healthSession !== HermesClient.defaultSession)
        #expect(HermesClient.healthSession.delegate is SameOriginRedirects)
        #expect(HermesClient.healthSession.configuration.urlCache == nil)
        #expect(HermesClient.healthSession.configuration.httpMaximumConnectionsPerHost == 2)
    }

    /// The probe timeout for the liveness tests below. A loopback or stubbed `/health` answers in
    /// milliseconds, but on a machine starved of CPU (load above 70 per core) a 5 s probe timed
    /// out, read as busy and threw off the request counts. These tests check which connections
    /// and sessions carry the probes, never how fast they answer, so the timeout only has to
    /// outlast a starved scheduler (that whole run took 36.5 s), while a probe that truly never
    /// answers still fails within a minute.
    private static let probeTimeout: TimeInterval = 60

    @Test func livenessReusesPooledKeepAliveConnectionAndRecoversAfterSocketDrop() async throws {
        let server = try KeepAliveHealthServer()
        defer { server.stop() }

        let client = HermesClient(baseURL: server.baseURL, apiKey: "test-key")
        for _ in 0..<3 {
            let status = try await client.liveness(timeout: Self.probeTimeout)
            #expect(status == .answering)
        }
        // Three sequential probes reused at least one pooled keep-alive connection rather than
        // opening a fresh connection for every request.
        let beforeDrop = server.acceptedConnections
        #expect(beforeDrop >= 1 && beforeDrop < server.servedRequests)
        #expect(server.servedRequests == 3)

        // Dropping the idle keep-alive socket recovers on a new connection (whether URLSession's
        // pool notices EOF and reconnects itself or liveness runs its explicit checkingSession()
        // retry).
        server.dropCurrentClientSocket()
        let recovered = try await client.liveness(timeout: Self.probeTimeout)
        #expect(recovered == .answering)
        #expect(server.acceptedConnections >= beforeDrop + 1)
        #expect(server.servedRequests == 4)
    }

    @Test func livenessExplicitRetryUsesFreshSessionAfterStaleTransportFailure() async throws {
        // 1. Reused primary socket fails with a transport error -> explicit fresh retry succeeds.
        let recoverHost = "liveness-retry-ok-\(UUID().uuidString).test"
        LivenessStubProtocol.register(host: recoverHost, slot: PrimaryLivenessStubProtocol.slot, outcome: .fail(.networkConnectionLost))
        LivenessStubProtocol.register(host: recoverHost, slot: RetryLivenessStubProtocol.slot, outcome: .http(status: 200))
        defer { LivenessStubProtocol.unregister(host: recoverHost) }

        let primaryOK = PrimaryLivenessStubProtocol.makeSession()
        defer { primaryOK.finishTasksAndInvalidate() }
        let retryCreationsOK = Mutex(0)
        let recoverClient = HermesClient(baseURL: URL(string: "http://\(recoverHost):8642")!, apiKey: "test-key")

        let recovered = try await recoverClient.liveness(
            timeout: Self.probeTimeout,
            primarySession: primaryOK,
            makeRetrySession: {
                retryCreationsOK.withLock { $0 += 1 }
                return RetryLivenessStubProtocol.makeSession()
            },
            assumePrimaryConnectionReused: true
        )
        #expect(recovered == .answering)
        #expect(retryCreationsOK.withLock { $0 } == 1)
        let primaryOKRequests = LivenessStubProtocol.requests(host: recoverHost, slot: PrimaryLivenessStubProtocol.slot)
        let retryOKRequests = LivenessStubProtocol.requests(host: recoverHost, slot: RetryLivenessStubProtocol.slot)
        #expect(primaryOKRequests.count == 1)
        #expect(retryOKRequests.count == 1)
        #expect(primaryOKRequests.first?.url?.path() == "/health")
        #expect(primaryOKRequests.first?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(retryOKRequests.first?.url?.path() == "/health")
        #expect(retryOKRequests.first?.value(forHTTPHeaderField: "Authorization") == nil)

        // 2. Both primary and fresh retry fail -> reports unreachable cleanly without a second retry.
        let bothFailHost = "liveness-retry-fail-\(UUID().uuidString).test"
        LivenessStubProtocol.register(host: bothFailHost, slot: PrimaryLivenessStubProtocol.slot, outcome: .fail(.networkConnectionLost))
        LivenessStubProtocol.register(host: bothFailHost, slot: RetryLivenessStubProtocol.slot, outcome: .fail(.cannotConnectToHost))
        defer { LivenessStubProtocol.unregister(host: bothFailHost) }

        let primaryFail = PrimaryLivenessStubProtocol.makeSession()
        defer { primaryFail.finishTasksAndInvalidate() }
        let retryCreationsFail = Mutex(0)
        let failClient = HermesClient(baseURL: URL(string: "http://\(bothFailHost):8642")!, apiKey: "test-key")

        let unreachable = try await failClient.liveness(
            timeout: Self.probeTimeout,
            primarySession: primaryFail,
            makeRetrySession: {
                retryCreationsFail.withLock { $0 += 1 }
                return RetryLivenessStubProtocol.makeSession()
            },
            assumePrimaryConnectionReused: true
        )
        #expect(unreachable == .unreachable(.unreachable(host: bothFailHost, reason: .cannotConnect)))
        #expect(retryCreationsFail.withLock { $0 } == 1)
        #expect(LivenessStubProtocol.requests(host: bothFailHost, slot: PrimaryLivenessStubProtocol.slot).count == 1)
        #expect(LivenessStubProtocol.requests(host: bothFailHost, slot: RetryLivenessStubProtocol.slot).count == 1)

        // 3. Transport failure on a non-reused connection does not spin up a retry session.
        let freshFailHost = "liveness-no-retry-\(UUID().uuidString).test"
        LivenessStubProtocol.register(host: freshFailHost, slot: PrimaryLivenessStubProtocol.slot, outcome: .fail(.networkConnectionLost))
        LivenessStubProtocol.register(host: freshFailHost, slot: RetryLivenessStubProtocol.slot, outcome: .http(status: 200))
        defer { LivenessStubProtocol.unregister(host: freshFailHost) }

        let primaryFreshFail = PrimaryLivenessStubProtocol.makeSession()
        defer { primaryFreshFail.finishTasksAndInvalidate() }
        let retryCreationsNone = Mutex(0)
        let noRetryClient = HermesClient(baseURL: URL(string: "http://\(freshFailHost):8642")!, apiKey: "test-key")

        let noRetry = try await noRetryClient.liveness(
            timeout: Self.probeTimeout,
            primarySession: primaryFreshFail,
            makeRetrySession: {
                retryCreationsNone.withLock { $0 += 1 }
                return RetryLivenessStubProtocol.makeSession()
            },
            assumePrimaryConnectionReused: false
        )
        #expect(noRetry == .unreachable(.unreachable(host: freshFailHost, reason: .connectionLost)))
        #expect(retryCreationsNone.withLock { $0 } == 0)
        #expect(LivenessStubProtocol.requests(host: freshFailHost, slot: PrimaryLivenessStubProtocol.slot).count == 1)
        #expect(LivenessStubProtocol.requests(host: freshFailHost, slot: RetryLivenessStubProtocol.slot).isEmpty)

        // 4. Cancellation on the primary probe rethrows CancellationError without retrying.
        let cancelHost = "liveness-cancel-\(UUID().uuidString).test"
        LivenessStubProtocol.register(host: cancelHost, slot: PrimaryLivenessStubProtocol.slot, outcome: .fail(.cancelled))
        LivenessStubProtocol.register(host: cancelHost, slot: RetryLivenessStubProtocol.slot, outcome: .http(status: 200))
        defer { LivenessStubProtocol.unregister(host: cancelHost) }

        let primaryCancel = PrimaryLivenessStubProtocol.makeSession()
        defer { primaryCancel.finishTasksAndInvalidate() }
        let retryCreationsCancel = Mutex(0)
        let cancelClient = HermesClient(baseURL: URL(string: "http://\(cancelHost):8642")!, apiKey: "test-key")

        await #expect(throws: CancellationError.self) {
            _ = try await cancelClient.liveness(
                timeout: Self.probeTimeout,
                primarySession: primaryCancel,
                makeRetrySession: {
                    retryCreationsCancel.withLock { $0 += 1 }
                    return RetryLivenessStubProtocol.makeSession()
                },
                assumePrimaryConnectionReused: true
            )
        }
        #expect(retryCreationsCancel.withLock { $0 } == 0)
        #expect(LivenessStubProtocol.requests(host: cancelHost, slot: RetryLivenessStubProtocol.slot).isEmpty)
    }

    @Test func gatewaySocketHeartbeatLengthensInBackground() {
        #expect(GatewaySocket.HeartbeatCadence.current(inBackground: false) == .foreground)
        #expect(GatewaySocket.HeartbeatCadence.foreground.interval == 10)
        #expect(GatewaySocket.HeartbeatCadence.foreground.staleAfter == 75)

        #expect(GatewaySocket.HeartbeatCadence.current(inBackground: true) == .background)
        #expect(GatewaySocket.HeartbeatCadence.background.interval == 60)
        #expect(GatewaySocket.HeartbeatCadence.background.staleAfter == 180)

        let prior = GatewaySocket.isAppInBackground
        defer { GatewaySocket.setAppInBackground(prior) }
        GatewaySocket.setAppInBackground(true)
        #expect(GatewaySocket.isAppInBackground)
        GatewaySocket.setAppInBackground(false)
        #expect(!GatewaySocket.isAppInBackground)
    }

    // MARK: - Inactive -> active worker re-entry, foreground unread reconciliation, MotionVisibility

    @Test func pushSyncWorkerReentryAfterBriefInactivityDrainsPendingAndSubsequentChanges() async {
        // Simulates a suspended gen-1 sync request interrupted by a brief inactive -> active
        // transition (generation bump without entering background), followed by a new chat change.
        final class RunnerState: @unchecked Sendable {
            private let lock = NSLock()
            var gate = PushPresenceGate()
            var coordinator = PushSyncWorkerCoordinator()
            var drained: [(gen: Int, dirty: PushSyncCoalescer.Dirty)] = []
            var suspendedContinuation: CheckedContinuation<Void, Never>?
            var firstWorkerEntered: CheckedContinuation<Void, Never>?

            func withLock<T>(_ body: (RunnerState) -> T) -> T {
                lock.lock()
                defer { lock.unlock() }
                return body(self)
            }
        }

        let state = RunnerState()
        let gen1 = state.withLock { $0.gate.didBecomeActive() }
        let start1 = state.withLock { $0.coordinator.enqueue(.gateways, generation: gen1) }
        guard case .start(let worker1ID, let cancel1) = start1 else {
            Issue.record("Expected worker 1 to start")
            return
        }
        #expect(!cancel1)

        // Launch worker 1, which suspends mid-request.
        let task1 = Task {
            defer { state.withLock { $0.coordinator.finish(workerID: worker1ID) } }
            while state.withLock({ $0.gate.canSendForeground(for: gen1) }) {
                guard let batch = state.withLock({ $0.coordinator.takeBatch(for: worker1ID) }) else { break }
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    state.withLock { s in
                        s.suspendedContinuation = cont
                        s.firstWorkerEntered?.resume()
                        s.firstWorkerEntered = nil
                    }
                }
                if state.withLock({ $0.gate.canSendForeground(for: gen1) }) {
                    state.withLock { $0.drained.append((gen1, batch)) }
                }
            }
        }

        // Wait until worker 1 is suspended inside its request.
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            state.withLock { s in
                if s.suspendedContinuation != nil {
                    cont.resume()
                } else {
                    s.firstWorkerEntered = cont
                }
            }
        }

        // Brief inactive -> active without backgrounding: generation advances while task1 is suspended.
        let gen2 = state.withLock { $0.gate.didBecomeActive() }
        let start2 = state.withLock { $0.coordinator.enqueue(.all, generation: gen2) }
        guard case .start(let worker2ID, let cancel2) = start2 else {
            Issue.record("Expected replacement worker 2 to retire suspended worker 1")
            return
        }
        #expect(cancel2)

        // Worker 2 drains `.all` while worker 1 is still suspended.
        let task2 = Task {
            defer { state.withLock { $0.coordinator.finish(workerID: worker2ID) } }
            while state.withLock({ $0.gate.canSendForeground(for: gen2) }) {
                guard let batch = state.withLock({ $0.coordinator.takeBatch(for: worker2ID) }) else { break }
                state.withLock { $0.drained.append((gen2, batch)) }
            }
        }
        await task2.value

        // Now resume suspended worker 1; it must exit without clobbering or stalling future syncs.
        state.withLock { s in
            s.suspendedContinuation?.resume()
            s.suspendedContinuation = nil
        }
        await task1.value
        #expect(!state.withLock { $0.coordinator.isRunning })

        // Subsequent chat change must start cleanly and drain.
        let start3 = state.withLock { $0.coordinator.enqueue(.botChats, generation: gen2) }
        guard case .start(let worker3ID, let cancel3) = start3 else {
            Issue.record("Expected worker 3 to drain subsequent chat change")
            return
        }
        #expect(!cancel3)
        let batch3 = state.withLock { $0.coordinator.takeBatch(for: worker3ID) }
        #expect(batch3 == .botChats)
        state.withLock { $0.coordinator.finish(workerID: worker3ID) }
        #expect(!state.withLock { $0.coordinator.isRunning })

        let drained = state.withLock { $0.drained }
        #expect(drained.count == 1)
        #expect(drained[0].gen == gen2)
        #expect(drained[0].dirty == .all)
    }

    @Test func unreadBufferForegroundNoticeInvalidatesAndReconcilesWithoutActivation() {
        let suite = "co.caffeinatedcode.hermes.test.fg-unread.\(UUID().uuidString)"
        let defaults = CountingUserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let shared = PushShared(defaults: defaults)
        shared.badgeMode = .unreadChats
        let gw = UUID()
        let emptySnapshot = UnreadSyncBuffer.Snapshot(
            chats: [],
            awaiting: [],
            countable: CountableChats(ids: ["chat-visible", "chat-offscreen", "chat-read"])
        )

        var buffer = UnreadSyncBuffer()
        let firstSubmit = buffer.submit(emptySnapshot, gateway: gw)
        #expect(firstSubmit)
        _ = buffer.flush(into: shared)
        #expect(shared.badge == 0)

        // Single-chat foreground notice: extension writes `noteUnread` for the currently open chat.
        let visibleNotice = PushNotice(kind: .reply, id: "n1", title: "Hermes", body: "Done", sessionID: "chat-visible")
        let offscreenNotice = PushNotice(kind: .reply, id: "n2", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        shared.noteUnread(visibleNotice, gateway: gw)
        #expect(shared.badge == 1)

        // Reconciling only the visible notice clears chat-visible immediately without activation.
        let reconciledSingle = buffer.reconcileVisibleNotice(visibleNotice, gateway: gw)
        #expect(reconciledSingle)
        #expect(buffer.hasPending)
        _ = buffer.flush(into: shared)
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)

        // Multi-chat background lifecycle reproduction:
        // Persist empty snapshot with A and B countable and no pending snapshot. Before the roster
        // catches up, extension calls noteUnread for offscreen B, then visible A.
        let repersisted = buffer.submit(emptySnapshot, gateway: gw)
        #expect(repersisted)
        _ = buffer.flush(into: shared)
        #expect(shared.badge == 0)
        #expect(!buffer.hasPending)

        shared.noteUnread(offscreenNotice, gateway: gw)
        buffer.noteOffscreenNotice(offscreenNotice, gateway: gw)
        #expect(shared.badge == 1)
        shared.noteUnread(visibleNotice, gateway: gw)
        #expect(shared.badge == 2)

        // Foreground delivery of visible A clears ONLY A, leaving offscreen B intact (badge == 1).
        let reconciledMulti = buffer.reconcileVisibleNotice(visibleNotice, gateway: gw)
        #expect(reconciledMulti)
        let flushedForeground = buffer.flush(into: shared)
        #expect(flushedForeground)
        #expect(shared.unread(gateway: gw).map(\.ids) == [["chat-offscreen"]])
        #expect(shared.badge == 1)

        // App backgrounds before the roster catches up: didEnterBackground -> frontMoved submits
        // the still-empty snapshot. Flushing it must preserve offscreen B (badge == 1).
        let submittedOnBackground = buffer.submit(emptySnapshot, gateway: gw)
        #expect(submittedOnBackground)
        _ = buffer.flush(into: shared)
        #expect(shared.unread(gateway: gw).map(\.ids) == [["chat-offscreen"]])
        #expect(shared.badge == 1)

        // With B retained and reconciled, repeated identical submits + flushes must hit the
        // memoized zero-I/O fast path (0 reads and 0 writes on CountingUserDefaults).
        defaults.resetCounts()
        let repeatedWhileRetained1 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedWhileRetained1)
        let flushedRepeated1 = buffer.flush(into: shared)
        #expect(!flushedRepeated1)
        let repeatedWhileRetained2 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedWhileRetained2)
        let flushedRepeated2 = buffer.flush(into: shared)
        #expect(!flushedRepeated2)
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)
        #expect(buffer.retainedOffscreen(gateway: gw).map(\.ids) == [["chat-offscreen"]])
        #expect(shared.badge == 1)

        // Continuing the background resubmission state into `reportAway`: with one online
        // push-enabled gateway, no requests, shared badge == 1 for B, and empty roster
        // badgeChats/awaitingChats, the outgoing away unread payload must include B's actual
        // session ID so its count matches `shown == 1` (preventing plugin badge reset to 0).
        let shownOnLeaving = shared.badge
        let awayAfterBackground = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: emptySnapshot.countable,
            reads: shared.reads(gateway: gw),
            isMuted: { shared.isMuted(gateway: gw, keys: $0) }
        )
        #expect(shownOnLeaving == 1)
        #expect(awayAfterBackground.chats == ["chat-offscreen"])
        #expect(awayAfterBackground.rooms.isEmpty)
        #expect(awayAfterBackground.count == shownOnLeaving)

        // Replacement of a queued snapshot while offscreen B is pending must also preserve B
        // and re-memoize cleanly afterward.
        let otherCountable = UnreadSyncBuffer.Snapshot(
            chats: [],
            awaiting: [],
            countable: CountableChats(ids: ["chat-visible", "chat-offscreen", "chat-read", "chat-extra"])
        )
        let queuedFirst = buffer.submit(otherCountable, gateway: gw)
        #expect(queuedFirst)
        let replacedQueued = buffer.submit(emptySnapshot, gateway: gw)
        #expect(replacedQueued)
        _ = buffer.flush(into: shared)
        #expect(shared.unread(gateway: gw).map(\.ids) == [["chat-offscreen"]])
        #expect(shared.badge == 1)
        defaults.resetCounts()
        let repeatedAfterReplace = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedAfterReplace)
        _ = buffer.flush(into: shared)
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)

        // Pruning (a): once the app accounts for B in snapshot.chats, offscreen tracking clears,
        // and a subsequent read (empty snapshot) drops B and keeps zero-I/O memoization.
        let accountedForB = UnreadSyncBuffer.Snapshot(
            chats: [UnreadChat(key: "chat-offscreen", ids: ["chat-offscreen"], since: .now)],
            awaiting: [],
            countable: emptySnapshot.countable
        )
        let submittedAccounted = buffer.submit(accountedForB, gateway: gw)
        #expect(submittedAccounted)
        _ = buffer.flush(into: shared)
        #expect(shared.unread(gateway: gw).map(\.ids) == [["chat-offscreen"]])
        #expect(shared.badge == 1)
        let submittedAfterAccounted = buffer.submit(emptySnapshot, gateway: gw)
        #expect(submittedAfterAccounted)
        _ = buffer.flush(into: shared)
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)
        defaults.resetCounts()
        let duplicateEmptyAfterClean = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!duplicateEmptyAfterClean)
        _ = buffer.flush(into: shared)
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)

        // Pruning (b1): local noteRead removes tracked offscreen B and clears badge even when the
        // app's snapshot remains empty.
        let t0 = Date(timeIntervalSince1970: 50_000)
        var timedB = PushNotice(kind: .reply, id: "n2-b1", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        timedB.sentAt = t0
        shared.noteUnread(timedB, gateway: gw, at: t0)
        buffer.noteOffscreenNotice(timedB, gateway: gw, at: t0)
        #expect(shared.badge == 1)
        let queuedB1 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedB1)
        _ = buffer.flush(into: shared, at: t0)
        #expect(shared.badge == 1)
        let clearedLocalRead = buffer.noteRead(chats: ["chat-offscreen"], rooms: [], gateway: gw)
        #expect(clearedLocalRead)
        let queuedAfterLocalRead = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedAfterLocalRead)
        _ = buffer.flush(into: shared, at: t0.addingTimeInterval(5))
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)
        defaults.resetCounts()
        let repeatedAfterLocalRead = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedAfterLocalRead)
        _ = buffer.flush(into: shared, at: t0.addingTimeInterval(6))
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)

        // Pruning (b2): remote read marks (`followReads` -> `shared.noteRead` + `buffer.noteRead`)
        // invalidate memoization and clear tracked offscreen B on the next empty flush.
        let t1 = t0.addingTimeInterval(60)
        var timedB2 = PushNotice(kind: .reply, id: "n2-b2", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        timedB2.sentAt = t1
        shared.noteUnread(timedB2, gateway: gw, at: t1)
        buffer.noteOffscreenNotice(timedB2, gateway: gw, at: t1)
        let queuedB2 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedB2)
        _ = buffer.flush(into: shared, at: t1)
        #expect(shared.badge == 1)
        let remoteMarks = ReadMarks(chats: ["chat-offscreen": t1.addingTimeInterval(5)])
        shared.noteRead(remoteMarks, gateway: gw, at: t1.addingTimeInterval(5))
        buffer.noteRead(remoteMarks, gateway: gw)
        let queuedAfterRemoteRead = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedAfterRemoteRead)
        _ = buffer.flush(into: shared, at: t1.addingTimeInterval(6))
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)
        defaults.resetCounts()
        let repeatedAfterRemoteRead = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedAfterRemoteRead)
        _ = buffer.flush(into: shared, at: t1.addingTimeInterval(7))
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)

        // Pruning (c): muting B (`sharePushMutes` -> `setMutes` + `noteMutesChanged`) invalidates
        // memoization while B is tracked offscreen and clears B on the next empty flush.
        let t2 = t1.addingTimeInterval(60)
        var timedB3 = PushNotice(kind: .reply, id: "n2-c", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        timedB3.sentAt = t2
        shared.noteUnread(timedB3, gateway: gw, at: t2)
        buffer.noteOffscreenNotice(timedB3, gateway: gw, at: t2)
        let queuedB3 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedB3)
        _ = buffer.flush(into: shared, at: t2)
        #expect(shared.badge == 1)
        // Unchanged submit before mute still performs 0 reads and 0 writes.
        defaults.resetCounts()
        let repeatedBeforeMute = buffer.submit(emptySnapshot, gateway: gw)
        #expect(!repeatedBeforeMute)
        _ = buffer.flush(into: shared, at: t2.addingTimeInterval(1))
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)
        shared.setMutes(["chat-offscreen": t2.addingTimeInterval(3600)], gateway: gw)
        buffer.noteMutesChanged(gateway: gw)
        let queuedAfterMute = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedAfterMute)
        _ = buffer.flush(into: shared, at: t2.addingTimeInterval(5))
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)
        shared.setMutes([:], gateway: gw)
        buffer.noteMutesChanged(gateway: gw)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t2.addingTimeInterval(6))

        // Pruning (d): removing B from countable changes the Snapshot, invalidates memoization
        // naturally, clears B cleanly, and drops badge to 0.
        let t3 = t2.addingTimeInterval(60)
        var timedB4 = PushNotice(kind: .reply, id: "n2-d", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        timedB4.sentAt = t3
        shared.noteUnread(timedB4, gateway: gw, at: t3)
        buffer.noteOffscreenNotice(timedB4, gateway: gw, at: t3)
        let queuedB4 = buffer.submit(emptySnapshot, gateway: gw)
        #expect(queuedB4)
        _ = buffer.flush(into: shared, at: t3)
        #expect(shared.badge == 1)
        let withoutB = UnreadSyncBuffer.Snapshot(
            chats: [],
            awaiting: [],
            countable: CountableChats(ids: ["chat-visible"])
        )
        let queuedWithoutB = buffer.submit(withoutB, gateway: gw)
        #expect(queuedWithoutB)
        _ = buffer.flush(into: shared, at: t3.addingTimeInterval(5))
        #expect(shared.unread(gateway: gw).isEmpty)
        #expect(shared.badge == 0)
        defaults.resetCounts()
        let repeatedAfterCountable = buffer.submit(withoutB, gateway: gw)
        #expect(!repeatedAfterCountable)
        _ = buffer.flush(into: shared, at: t3.addingTimeInterval(6))
        #expect(defaults.reads == 0)
        #expect(defaults.writes == 0)
    }

    @Test func awayUnreadListsPreserveRetainedOffscreenSessionBotAndRoomWithExclusions() {
        let suite = "co.caffeinatedcode.hermes.test.away-unread.\(UUID().uuidString)"
        let defaults = CountingUserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let shared = PushShared(defaults: defaults)
        shared.badgeMode = .unreadChats
        let gw = UUID()
        let t0 = Date(timeIntervalSince1970: 70_000)

        let countable = CountableChats(
            ids: ["chat-visible", "chat-offscreen", "sess-ops-old"],
            bots: ["ops"],
            rooms: ["room-ops"],
            unmarked: ["chat-unmarked"]
        )
        let emptySnapshot = UnreadSyncBuffer.Snapshot(chats: [], awaiting: [], countable: countable)
        var buffer = UnreadSyncBuffer()
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t0)

        // 1. Direct chat offscreen notice after background resubmission (empty roster chats/awaiting):
        // resolves to workspace live session ID when available, or actual session ID fallback.
        var directNotice = PushNotice(kind: .reply, id: "aw-1", title: "Hermes", body: "Ping", sessionID: "chat-offscreen")
        directNotice.sentAt = t0
        shared.noteUnread(directNotice, gateway: gw, at: t0)
        buffer.noteOffscreenNotice(directNotice, gateway: gw, at: t0)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t0)
        #expect(shared.badge == 1)

        let directFallback = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            reads: shared.reads(gateway: gw)
        )
        #expect(directFallback.chats == ["chat-offscreen"])
        #expect(directFallback.rooms.isEmpty)
        #expect(directFallback.count == shared.badge)

        let directResolved = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            reads: shared.reads(gateway: gw),
            resolveSession: { $0 == "chat-offscreen" ? "chat-offscreen-live" : nil }
        )
        #expect(directResolved.chats == ["chat-offscreen-live"])
        #expect(directResolved.count == shared.badge)

        // Deduplication against badgeChats and awaitingChats by isSameChat.
        let rosterDirect = UnreadChat(key: "stable-offscreen", ids: ["chat-offscreen", "stable-offscreen"], since: t0)
        let dedupedBadge = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [rosterDirect],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            resolveSession: { $0 == "stable-offscreen" ? "chat-offscreen-live" : nil }
        )
        #expect(dedupedBadge.chats == ["chat-offscreen-live"])
        #expect(dedupedBadge.count == 1)

        let dedupedAwaiting = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [rosterDirect],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            resolveSession: { $0 == "stable-offscreen" ? "chat-offscreen-live" : nil }
        )
        #expect(dedupedAwaiting.chats == ["chat-offscreen-live"])
        #expect(dedupedAwaiting.count == 1)

        // Read, mute, and countable/unmarked exclusions drop retained B from away lists.
        let excludedByRead = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            reads: ReadMarks(chats: ["chat-offscreen": t0.addingTimeInterval(1)])
        )
        #expect(excludedByRead == UnreadSyncBuffer.AwayUnread())

        let excludedByMute = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            isMuted: { $0.contains("chat-offscreen") }
        )
        #expect(excludedByMute == UnreadSyncBuffer.AwayUnread())

        let excludedByCountable = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: CountableChats(ids: ["chat-visible"])
        )
        #expect(excludedByCountable == UnreadSyncBuffer.AwayUnread())

        let excludedByUnmarked = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: CountableChats(ids: ["chat-offscreen"], unmarked: ["chat-offscreen"])
        )
        #expect(excludedByUnmarked == UnreadSyncBuffer.AwayUnread())

        // Clear direct chat before checking room & bot cases independently.
        _ = buffer.noteRead(chats: ["chat-offscreen"], rooms: [], gateway: gw)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t0.addingTimeInterval(2))
        #expect(shared.badge == 0)

        // 2. Group room offscreen notice: away payload carries `rooms == ["room-ops"]` matching shown == 1.
        let t1 = t0.addingTimeInterval(10)
        var roomNotice = PushNotice(kind: .reply, id: "aw-room", title: "Ops", body: "Ready", roomID: "room-ops")
        roomNotice.sentAt = t1
        shared.noteUnread(roomNotice, gateway: gw, at: t1)
        buffer.noteOffscreenNotice(roomNotice, gateway: gw, at: t1)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t1)
        #expect(shared.badge == 1)

        let awayRoom = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable
        )
        #expect(awayRoom.chats.isEmpty)
        #expect(awayRoom.rooms == ["room-ops"])
        #expect(awayRoom.count == shared.badge)

        let mutedRoom = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            isMuted: { $0.contains("group:room-ops") }
        )
        #expect(mutedRoom == UnreadSyncBuffer.AwayUnread())

        _ = buffer.noteRead(chats: [], rooms: ["room-ops"], gateway: gw)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t1.addingTimeInterval(2))
        #expect(shared.badge == 0)

        // 3. Bot chat offscreen notice: resolves canonical session ID (or falls back to entry.ids.first).
        let t2 = t1.addingTimeInterval(10)
        var botNotice = PushNotice(kind: .reply, id: "aw-bot", title: "Ops", body: "Done", sessionID: "sess-ops-old", bot: "Ops")
        botNotice.profile = "ops"
        botNotice.sentAt = t2
        shared.noteUnread(botNotice, gateway: gw, at: t2)
        buffer.noteOffscreenNotice(botNotice, gateway: gw, at: t2)
        _ = buffer.submit(emptySnapshot, gateway: gw)
        _ = buffer.flush(into: shared, at: t2)
        #expect(shared.badge == 1)

        let awayBotCanonical = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable,
            resolveBotSession: { $0 == "ops" ? "sess-ops-canonical" : nil }
        )
        #expect(awayBotCanonical.chats == ["sess-ops-canonical"])
        #expect(awayBotCanonical.rooms.isEmpty)
        #expect(awayBotCanonical.count == shared.badge)

        let awayBotFallback = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: shared.unread(gateway: gw),
            retained: buffer.retainedOffscreen(gateway: gw),
            countable: countable
        )
        #expect(awayBotFallback.chats == ["sess-ops-old"])
        #expect(awayBotFallback.count == shared.badge)
    }

    @Test func awayUnreadListsLargeSyntheticListPreservesOrderAndMatchesPairwiseDeduplication() {
        let t0 = Date(timeIntervalSince1970: 90_000)

        var badgeChats: [UnreadChat] = []
        var awaitingChats: [UnreadChat] = []
        var onBadge: [UnreadChat] = []
        var retained: [UnreadChat] = []
        var countableIDs: Set<String> = []
        var countableBots: Set<String> = []
        var countableRooms: Set<String> = []
        var unmarkedIDs: Set<String> = []
        var readChats: [String: Date] = [:]
        var mutedKeys: Set<String> = []

        // 240 distinct direct chats interleaved with canonical-key and alias duplicates.
        for i in 0..<240 {
            let stable = "stable-\(i)"
            let sess = "sess-\(i)"
            let root = "root-\(i)"
            badgeChats.append(UnreadChat(key: stable, ids: [sess, root], since: t0))
            countableIDs.formUnion([stable, sess, root])
            if i % 12 == 0 {
                // Duplicate by canonical key with disjoint ids.
                badgeChats.append(UnreadChat(key: stable, ids: ["other-\(i)"], since: t0.addingTimeInterval(1)))
            }
            if i % 15 == 0 {
                // Duplicate by session alias only (`push:` entry from the extension).
                badgeChats.append(UnreadChat(key: "push:\(root)", ids: [root], since: t0.addingTimeInterval(2)))
            }
        }

        // Non-transitive alias edge case: A = [tx-a], B = [tx-a, tx-b] (skipped as duplicate of A),
        // C = [tx-b] (must be kept because B was never added to counted).
        badgeChats.append(UnreadChat(key: "tx-key-a", ids: ["tx-a"], since: t0))
        badgeChats.append(UnreadChat(key: "tx-key-b", ids: ["tx-a", "tx-b"], since: t0))
        badgeChats.append(UnreadChat(key: "tx-key-c", ids: ["tx-b"], since: t0))
        countableIDs.formUnion(["tx-a", "tx-b"])

        // 40 distinct group rooms interleaved with room-ID duplicates under alternate keys.
        for r in 0..<40 {
            let roomID = "room-\(r)"
            badgeChats.append(UnreadChat(key: "group:\(roomID)", room: roomID, since: t0))
            countableRooms.insert(roomID)
            if r % 4 == 0 {
                badgeChats.append(UnreadChat(key: "alt-group:\(roomID)", room: roomID, since: t0.addingTimeInterval(1)))
            }
        }

        // 40 distinct Bot chats interleaved with Bot-key duplicates carrying empty or alternate ids.
        for b in 0..<40 {
            let botName = "bot-\(b)"
            badgeChats.append(UnreadChat(key: "bot:\(botName)", ids: ["bot-sess-\(b)"], since: t0))
            countableBots.insert(botName)
            if b % 5 == 0 {
                badgeChats.append(UnreadChat(key: "bot:\(botName)", ids: [], since: t0.addingTimeInterval(1)))
                badgeChats.append(UnreadChat(key: "bot:\(botName)", ids: ["bot-sess-\(b)-alt"], since: t0.addingTimeInterval(2)))
            }
        }

        // Awaiting chats: duplicates of badgeChats (skipped), new chats on badge (kept in order),
        // and new chats absent from onBadge (skipped).
        for i in 0..<20 {
            let dup = UnreadChat(key: "push:sess-\(i)", ids: ["sess-\(i)"], since: t0)
            awaitingChats.append(dup)
            onBadge.append(dup)
        }
        for i in 0..<15 {
            let awaiting = UnreadChat(key: "await-direct-\(i)", ids: ["await-sess-\(i)"], since: t0)
            awaitingChats.append(awaiting)
            onBadge.append(UnreadChat(key: "push:await-sess-\(i)", ids: ["await-sess-\(i)"], since: t0))
        }
        let awaitingRoom = UnreadChat(key: "group:room-await", room: "room-await", since: t0)
        awaitingChats.append(awaitingRoom)
        onBadge.append(UnreadChat(key: "alt:room-await", room: "room-await", since: t0))
        let awaitingBot = UnreadChat(key: "bot:bot-await", ids: ["bot-await-sess"], since: t0)
        awaitingChats.append(awaitingBot)
        onBadge.append(UnreadChat(key: "bot:bot-await", ids: [], since: t0))
        for i in 0..<10 {
            awaitingChats.append(UnreadChat(key: "await-missing-\(i)", ids: ["await-missing-sess-\(i)"], since: t0))
        }

        // Retained entries: duplicates of counted, distinct retained direct/room/bot entries,
        // first-match tie-breakers on `onBadge`, and excluded-then-accepted alias pairs.
        for i in 0..<10 {
            let retDup = UnreadChat(key: "push:root-\(i)", ids: ["root-\(i)"], since: t0)
            retained.append(retDup)
            onBadge.append(retDup)
        }
        for i in 0..<25 {
            let id = "ret-sess-\(i)"
            countableIDs.insert(id)
            onBadge.append(UnreadChat(key: "push:\(id)", ids: [id], since: t0))
            retained.append(UnreadChat(key: "push:\(id)", ids: [id], since: t0))
        }
        countableRooms.insert("room-ret")
        onBadge.append(UnreadChat(key: "group:room-ret", room: "room-ret", since: t0))
        retained.append(UnreadChat(key: "group:room-ret", room: "room-ret", since: t0))

        countableBots.insert("bot-ret")
        onBadge.append(UnreadChat(key: "bot:bot-ret", ids: ["bot-ret-sess"], since: t0))
        retained.append(UnreadChat(key: "bot:bot-ret", ids: ["bot-ret-sess"], since: t0))

        // First-match tie-breaker on `onBadge`: entry 0 matches by alias (`tie-alias`),
        // entry 1 matches later by key (`tie-key`). `awayUnreadLists` must merge with entry 0.
        countableIDs.formUnion(["tie-alias", "tie-first-only", "tie-second-only"])
        onBadge.append(UnreadChat(key: "tie-first-key", ids: ["tie-alias", "tie-first-only"], since: t0))
        onBadge.append(UnreadChat(key: "tie-key", ids: ["tie-second-only"], since: t0.addingTimeInterval(50)))
        retained.append(UnreadChat(key: "tie-key", ids: ["tie-alias"], since: t0))

        // Rejected retained entry must not block a later retained entry sharing an alias:
        // earlier retained notice is already read (`since: t0`, read at `t0 + 5`), while the
        // later retained notice has a newer `since: t0 + 10` on a distinct `onBadge` entry.
        countableIDs.formUnion(["reopen-old", "reopen-shared", "reopen-new"])
        readChats["reopen-old"] = t0.addingTimeInterval(5)
        onBadge.append(UnreadChat(key: "push:reopen-old", ids: ["reopen-old", "reopen-shared"], since: t0))
        onBadge.append(UnreadChat(key: "push:reopen-new", ids: ["reopen-new"], since: t0.addingTimeInterval(10)))
        retained.append(UnreadChat(key: "push:reopen-old", ids: ["reopen-old", "reopen-shared"], since: t0))
        retained.append(UnreadChat(key: "push:reopen-new", ids: ["reopen-new", "reopen-shared"], since: t0.addingTimeInterval(10)))

        // Excluded retained entries: muted, unmarked, unlisted, and missing from onBadge.
        countableIDs.formUnion(["ret-muted", "ret-unmarked"])
        mutedKeys.insert("ret-muted")
        unmarkedIDs.insert("ret-unmarked")
        for id in ["ret-muted", "ret-unmarked", "ret-unlisted"] {
            let entry = UnreadChat(key: "push:\(id)", ids: [id], since: t0)
            onBadge.append(entry)
            retained.append(entry)
        }
        retained.append(UnreadChat(key: "push:ret-not-on-badge", ids: ["ret-not-on-badge"], since: t0))

        let countable = CountableChats(
            ids: countableIDs,
            bots: countableBots,
            rooms: countableRooms,
            unmarked: unmarkedIDs
        )
        let reads = ReadMarks(chats: readChats)
        let isMuted: ([String]) -> Bool = { keys in keys.contains { mutedKeys.contains($0) } }
        let resolveBotSession: (String) -> String? = { name in "canonical-\(name)" }
        let resolveSession: (String) -> String? = { key in
            if key == "tie-first-key" { return "resolved-tie-first" }
            if key == "tie-key" { return "resolved-tie-second" }
            if key.hasPrefix("stable-") { return "live-\(key)" }
            return nil
        }

        let actual = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: badgeChats,
            awaitingChats: awaitingChats,
            onBadge: onBadge,
            retained: retained,
            countable: countable,
            reads: reads,
            isMuted: isMuted,
            resolveBotSession: resolveBotSession,
            resolveSession: resolveSession
        )

        // Pairwise reference implementation matching the original `isSameChat`-scanning behavior.
        let expected: UnreadSyncBuffer.AwayUnread = {
            var counted: [UnreadChat] = []
            func appendUnique(_ chat: UnreadChat) {
                guard !counted.contains(where: { $0.isSameChat(as: chat) }) else { return }
                counted.append(chat)
            }
            for chat in badgeChats { appendUnique(chat) }
            for chat in awaitingChats where onBadge.contains(where: { chat.isSameChat(as: $0) }) {
                appendUnique(chat)
            }
            for entry in retained {
                guard let badgeEntry = onBadge.first(where: { entry.isSameChat(as: $0) }) else { continue }
                let mergedIDs = Array(Set(badgeEntry.ids).union(entry.ids)).sorted()
                let mergedKey = badgeEntry.key.hasPrefix("push:") && !entry.key.hasPrefix("push:")
                    ? entry.key : badgeEntry.key
                let candidate = UnreadChat(
                    key: mergedKey,
                    ids: mergedIDs,
                    room: badgeEntry.room ?? entry.room,
                    since: max(badgeEntry.since, entry.since)
                )
                guard !counted.contains(where: { $0.isSameChat(as: candidate) }) else { continue }
                guard !candidate.isRead(by: reads) else { continue }
                let noticeChat = ReadNotices.Chat(
                    ids: Set(candidate.ids),
                    profile: candidate.key.hasPrefix("bot:") ? String(candidate.key.dropFirst(4)) : nil,
                    room: candidate.room
                )
                guard countable.contains(noticeChat), !countable.isUnmarked(noticeChat) else { continue }
                var muteKeys = candidate.ids
                if !muteKeys.contains(candidate.key) { muteKeys.append(candidate.key) }
                if let room = candidate.room {
                    let roomKey = "group:\(room)"
                    if !muteKeys.contains(roomKey) { muteKeys.append(roomKey) }
                }
                guard !isMuted(muteKeys) else { continue }
                counted.append(candidate)
            }
            var chats: [String] = []
            var seenChats: Set<String> = []
            var rooms: [String] = []
            var seenRooms: Set<String> = []
            for chat in counted {
                if let room = chat.room {
                    if seenRooms.insert(room).inserted { rooms.append(room) }
                    continue
                }
                let resolvedID: String?
                if chat.key.hasPrefix("bot:") {
                    resolvedID = resolveBotSession(String(chat.key.dropFirst(4))) ?? chat.ids.first
                } else if let live = resolveSession(chat.key) {
                    resolvedID = live
                } else if let live = chat.ids.lazy.compactMap(resolveSession).first {
                    resolvedID = live
                } else if let firstID = chat.ids.first, !firstID.isEmpty {
                    resolvedID = firstID
                } else {
                    let stripped = chat.key.hasPrefix("push:") ? String(chat.key.dropFirst(5)) : chat.key
                    resolvedID = stripped.isEmpty ? nil : stripped
                }
                if let resolvedID, seenChats.insert(resolvedID).inserted {
                    chats.append(resolvedID)
                }
            }
            return UnreadSyncBuffer.AwayUnread(chats: chats, rooms: rooms)
        }()

        #expect(actual == expected)
        // 240 direct + 2 non-transitive (tx-a, tx-b) + 40 bots + 15 awaiting direct + 1 awaiting bot
        // + 25 retained direct + 1 retained bot + 1 tie-breaker + 1 reopened = 326 chats.
        #expect(actual.chats.count == 326)
        // 40 badge rooms + 1 awaiting room + 1 retained room = 42 rooms.
        #expect(actual.rooms.count == 42)
        // First-seen ordering spot checks across all sections.
        #expect(actual.chats.first == "live-stable-0")
        #expect(actual.chats[239] == "live-stable-239")
        #expect(actual.chats[240] == "tx-a")
        #expect(actual.chats[241] == "tx-b")
        #expect(actual.chats[242] == "canonical-bot-0")
        #expect(actual.chats.contains("resolved-tie-first"))
        #expect(!actual.chats.contains("resolved-tie-second"))
        #expect(actual.chats.last == "reopen-new")
        #expect(actual.rooms.first == "room-0")
        #expect(actual.rooms.last == "room-ret")
    }

    @Test func unreadChatIsSameChatAndAwayUnreadListsScaleCleanlyOnLargeLists() {
        let t0 = Date(timeIntervalSince1970: 95_000)

        // Direct checks of `UnreadChat.isSameChat` across empty, single, small (<= 8), and large (> 8)
        // alias arrays, plus `isRead(by:)`.
        let empty = UnreadChat(key: "k-empty", ids: [], since: t0)
        let single = UnreadChat(key: "k-single", ids: ["a1"], since: t0)
        let smallHit = UnreadChat(key: "k-small-hit", ids: ["x1", "x2", "a1", "x4"], since: t0)
        let smallPairHit = UnreadChat(key: "k-small-pair-hit", ids: ["z1", "x4"], since: t0)
        let smallMiss = UnreadChat(key: "k-small-miss", ids: ["y1", "y2", "y3"], since: t0)
        let largeA = UnreadChat(key: "k-large-a", ids: (0..<12).map { "la-\($0)" }, since: t0)
        let largeBHit = UnreadChat(key: "k-large-b", ids: (0..<16).map { $0 == 15 ? "la-11" : "lb-\($0)" }, since: t0)
        let largeBMiss = UnreadChat(key: "k-large-c", ids: (0..<10).map { "lc-\($0)" }, since: t0)

        #expect(!empty.isSameChat(as: single))
        #expect(single.isSameChat(as: smallHit))
        #expect(smallHit.isSameChat(as: single))
        #expect(smallHit.isSameChat(as: smallPairHit))
        #expect(smallPairHit.isSameChat(as: smallHit))
        #expect(!smallHit.isSameChat(as: smallMiss))
        #expect(largeA.isSameChat(as: largeBHit))
        #expect(largeBHit.isSameChat(as: largeA))
        #expect(!largeA.isSameChat(as: largeBMiss))
        #expect(!largeBMiss.isSameChat(as: largeA))

        let roomChat = UnreadChat(key: "group:r1", ids: ["s1"], room: "r1", since: t0)
        #expect(roomChat.isRead(by: ReadMarks(rooms: ["r1": t0])))
        #expect(!roomChat.isRead(by: ReadMarks(rooms: ["r1": t0.addingTimeInterval(-1)])))
        #expect(roomChat.isRead(by: ReadMarks(chats: ["s1": t0.addingTimeInterval(1)])))

        // Empty/idle fast path produces empty result cleanly with zero identity probes.
        var idleProbes = 0
        let idle = UnreadSyncBuffer.awayUnreadLists(
            badgeChats: [],
            awaitingChats: [],
            onBadge: [],
            identityProbes: &idleProbes
        )
        #expect(idle == UnreadSyncBuffer.AwayUnread())
        #expect(idleProbes == 0)

        struct ProportionalFixture {
            let badgeChats: [UnreadChat]
            let awaitingChats: [UnreadChat]
            let retained: [UnreadChat]
            let onBadge: [UnreadChat]
            let expectedChatCount: Int
        }

        func makeFixture(scale: Int) -> ProportionalFixture {
            let quarter = scale / 4
            let badgeChats = (0..<scale).map { i in
                UnreadChat(key: "large-chat-\(i)", ids: ["large-sess-\(i)", "large-root-\(i)"], since: t0)
            }
            let awaitingChats = (0..<quarter).map { i in
                UnreadChat(key: "large-await-\(i)", ids: ["large-await-sess-\(i)"], since: t0)
            }
            let retained = (0..<quarter).map { i in
                UnreadChat(key: "push:large-ret-\(i)", ids: ["large-ret-\(i)"], since: t0)
            }
            let onBadge = awaitingChats + retained + (0..<quarter).map { i in
                UnreadChat(key: "push:extra-badge-\(i)", ids: ["extra-badge-\(i)"], since: t0)
            }
            return ProportionalFixture(
                badgeChats: badgeChats,
                awaitingChats: awaitingChats,
                retained: retained,
                onBadge: onBadge,
                expectedChatCount: scale + quarter + quarter
            )
        }

        // 1. Deterministic identity-probe linearity across proportional fixture sizes (200, 400, 1000).
        func measureProbes(scale: Int) -> (result: UnreadSyncBuffer.AwayUnread, probes: Int) {
            let fixture = makeFixture(scale: scale)
            var probes = 0
            let result = UnreadSyncBuffer.awayUnreadLists(
                badgeChats: fixture.badgeChats,
                awaitingChats: fixture.awaitingChats,
                onBadge: fixture.onBadge,
                retained: fixture.retained,
                identityProbes: &probes
            )
            #expect(result.chats.count == fixture.expectedChatCount)
            #expect(result.rooms.isEmpty)
            #expect(result.chats.first == "large-sess-0")
            #expect(result.chats[scale - 1] == "large-sess-\(scale - 1)")
            #expect(result.chats[scale] == "large-await-sess-0")
            #expect(result.chats.last == "large-ret-\(scale / 4 - 1)")
            return (result, probes)
        }

        let probes200 = measureProbes(scale: 200).probes
        let probes400 = measureProbes(scale: 400).probes
        let probes1000 = measureProbes(scale: 1_000).probes
        #expect(probes200 > 0)
        #expect(probes200 <= 200 * 6)
        #expect(probes400 == probes200 * 2)
        #expect(probes1000 == probes200 * 5)

        // 2. Black-box public-API scaling bound: compare 16 calls at scale=100 (2,400 chats total)
        // against 1 call at scale=1,600 (2,400 chats total). Linear work yields a ~1x–2x ratio,
        // while quadratic pairwise scanning yields ~16x and fails the < 6.0 bound.
        let smallFixture = makeFixture(scale: 100)
        let largeFixture = makeFixture(scale: 1_600)
        let scaleFactor = 16

        func runPublic(_ fixture: ProportionalFixture) -> Int {
            UnreadSyncBuffer.awayUnreadLists(
                badgeChats: fixture.badgeChats,
                awaitingChats: fixture.awaitingChats,
                onBadge: fixture.onBadge,
                retained: fixture.retained
            ).chats.count
        }

        // Warm caches/allocators before timing.
        #expect(runPublic(smallFixture) == smallFixture.expectedChatCount)
        #expect(runPublic(largeFixture) == largeFixture.expectedChatCount)

        let clock = ContinuousClock()
        var bestSmallBatch = Duration.seconds(60)
        var bestLargeSingle = Duration.seconds(60)
        for _ in 0..<5 {
            let smallElapsed = clock.measure {
                var total = 0
                for _ in 0..<scaleFactor {
                    total += runPublic(smallFixture)
                }
                #expect(total == smallFixture.expectedChatCount * scaleFactor)
            }
            if smallElapsed < bestSmallBatch { bestSmallBatch = smallElapsed }

            let largeElapsed = clock.measure {
                #expect(runPublic(largeFixture) == largeFixture.expectedChatCount)
            }
            if largeElapsed < bestLargeSingle { bestLargeSingle = largeElapsed }
        }

        func nanoseconds(_ duration: Duration) -> Double {
            let (seconds, attoseconds) = duration.components
            return Double(seconds) * 1_000_000_000.0 + Double(attoseconds) / 1_000_000_000.0
        }
        let growthRatio = nanoseconds(bestLargeSingle) / max(1.0, nanoseconds(bestSmallBatch))
        #expect(growthRatio < 6.0)
    }

    @Test func motionVisibilitySeparatesHiddenFromInactiveAndLowPower() {
        // Mac visible active window: everything runs.
        let macActive = MotionVisibility(
            isMacOS: true, isScreenLocked: false, isOccluded: false,
            isBackground: false, isInactive: false, appearsActive: true,
            pausesWhenInactive: true, isLowPower: false
        )
        #expect(!macActive.isContentHidden)
        #expect(!macActive.pausesDecorativeMotion)

        // Mac visible non-key window (another window or app focused, side by side):
        // decorative motion pauses, Spinner stays visible (`isContentHidden == false`).
        let macVisibleNonKey = MotionVisibility(
            isMacOS: true, isScreenLocked: false, isOccluded: false,
            isBackground: false, isInactive: true, appearsActive: false,
            pausesWhenInactive: true, isLowPower: false
        )
        #expect(!macVisibleNonKey.isContentHidden)
        #expect(macVisibleNonKey.pausesDecorativeMotion)

        // Mac occluded (covered / minimized / another Space): both stop.
        let macOccluded = MotionVisibility(
            isMacOS: true, isScreenLocked: false, isOccluded: true,
            isBackground: false, isInactive: false, appearsActive: true,
            pausesWhenInactive: true, isLowPower: false
        )
        #expect(macOccluded.isContentHidden)
        #expect(macOccluded.pausesDecorativeMotion)

        // Mac screen locked: both stop.
        let macLocked = MotionVisibility(
            isMacOS: true, isScreenLocked: true, isOccluded: false,
            isBackground: false, isInactive: false, appearsActive: true,
            pausesWhenInactive: true, isLowPower: false
        )
        #expect(macLocked.isContentHidden)
        #expect(macLocked.pausesDecorativeMotion)

        // Low Power Mode while visible: decorative motion pauses, Spinner stays visible.
        let lowPower = MotionVisibility(
            isMacOS: true, isScreenLocked: false, isOccluded: false,
            isBackground: false, isInactive: false, appearsActive: true,
            pausesWhenInactive: true, isLowPower: true
        )
        #expect(!lowPower.isContentHidden)
        #expect(lowPower.pausesDecorativeMotion)

        // iOS/iPadOS inactive (e.g. Split View / Control Center) keeps Spinner visible; background hides it.
        let iosInactive = MotionVisibility(
            isMacOS: false, isBackground: false, isInactive: true, isLowPower: false
        )
        #expect(!iosInactive.isContentHidden)
        #expect(iosInactive.pausesDecorativeMotion)

        let iosBackground = MotionVisibility(
            isMacOS: false, isBackground: true, isInactive: false, isLowPower: false
        )
        #expect(iosBackground.isContentHidden)
        #expect(iosBackground.pausesDecorativeMotion)
    }
}

/// Minimal loopback HTTP/1.1 keep-alive server for verifying `HermesClient.healthSession`
/// connection reuse and recovery on a new connection after a dropped idle socket.
private final class KeepAliveHealthServer: @unchecked Sendable {
    let baseURL: URL
    private let listenFD: Int32
    private let state = Mutex<(accepted: Int, requests: Int, activeClientFD: Int32, stopped: Bool)>((0, 0, -1, false))
    private let queue = DispatchQueue(label: "hermes.test.health-server")

    var acceptedConnections: Int { state.withLock { $0.accepted } }
    var servedRequests: Int { state.withLock { $0.requests } }

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        let listenFlags = Darwin.fcntl(fd, F_GETFL, 0)
        guard listenFlags >= 0, Darwin.fcntl(fd, F_SETFL, listenFlags | O_NONBLOCK) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }

        let port = UInt16(bigEndian: bound.sin_port)
        self.listenFD = fd
        self.baseURL = URL(string: "http://127.0.0.1:\(port)")!

        queue.async { [weak self] in
            self?.serveLoop()
        }
    }

    func dropCurrentClientSocket() {
        state.withLock { s in
            if s.activeClientFD >= 0 {
                Darwin.shutdown(s.activeClientFD, SHUT_RDWR)
            }
        }
    }

    func stop() {
        state.withLock { s in
            s.stopped = true
            if s.activeClientFD >= 0 {
                Darwin.shutdown(s.activeClientFD, SHUT_RDWR)
            }
        }
        queue.sync {}
    }

    private func serveLoop() {
        defer { Darwin.close(listenFD) }
        let body = #"{"status":"ok"}"#
        let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: keep-alive\r\n\r\n\(body)"
        let responseBytes = Array(response.utf8)
        var buffer = [UInt8](repeating: 0, count: 4096)

        while !state.withLock({ $0.stopped }) {
            var pfd = pollfd(fd: listenFD, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 25)
            if ready == 0 { continue }
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            guard (pfd.revents & Int16(POLLIN)) != 0 else { break }
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR { continue }
                break
            }
            let clientFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
            if clientFlags >= 0 {
                _ = Darwin.fcntl(clientFD, F_SETFL, clientFlags & ~O_NONBLOCK)
            }
            var noSigPipe: Int32 = 1
            setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
            let stopped = state.withLock { s -> Bool in
                if s.stopped { return true }
                s.accepted += 1
                s.activeClientFD = clientFD
                return false
            }
            if stopped {
                Darwin.close(clientFD)
                break
            }

            while !state.withLock({ $0.stopped }) {
                let n = Darwin.recv(clientFD, &buffer, buffer.count, 0)
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { break }
                state.withLock { $0.requests += 1 }
                _ = responseBytes.withUnsafeBytes { ptr in
                    Darwin.send(clientFD, ptr.baseAddress, ptr.count, 0)
                }
            }

            state.withLock { s in
                if s.activeClientFD == clientFD {
                    s.activeClientFD = -1
                }
            }
            Darwin.close(clientFD)
        }
    }
}

/// Deterministic `URLProtocol` stub for isolating `HermesClient.liveness`'s primary probe and
/// explicit retry session without depending on loopback EOF timing.
private class LivenessStubProtocol: URLProtocol, @unchecked Sendable {
    enum Outcome: Sendable {
        case http(status: Int, body: Data = Data(#"{"status":"ok"}"#.utf8))
        case fail(URLError.Code)
    }

    struct RouteKey: Hashable, Sendable {
        let host: String
        let slot: String
    }

    struct RouteState: Sendable {
        var outcome: Outcome
        var requests: [URLRequest] = []
    }

    private static let routes = Mutex<[RouteKey: RouteState]>([:])

    class var slot: String { "" }

    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Self.self]
        return URLSession(configuration: configuration)
    }

    static func register(host: String, slot: String, outcome: Outcome) {
        routes.withLock { $0[RouteKey(host: host, slot: slot)] = RouteState(outcome: outcome) }
    }

    static func unregister(host: String) {
        routes.withLock { state in
            state.removeValue(forKey: RouteKey(host: host, slot: PrimaryLivenessStubProtocol.slot))
            state.removeValue(forKey: RouteKey(host: host, slot: RetryLivenessStubProtocol.slot))
        }
    }

    static func requests(host: String, slot: String) -> [URLRequest] {
        routes.withLock { $0[RouteKey(host: host, slot: slot)]?.requests ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = RouteKey(host: request.url?.host() ?? "", slot: type(of: self).slot)
        let outcome: Outcome? = Self.routes.withLock { state in
            guard var route = state[key] else { return nil }
            route.requests.append(request)
            state[key] = route
            return route.outcome
        }
        guard let outcome else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch outcome {
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .http(let status, let body):
            let http = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private final class PrimaryLivenessStubProtocol: LivenessStubProtocol, @unchecked Sendable {
    override class var slot: String { "primary" }
}

private final class RetryLivenessStubProtocol: LivenessStubProtocol, @unchecked Sendable {
    override class var slot: String { "retry" }
}
